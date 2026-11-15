#!/usr/bin/env bash
# silent.sh <cmd...>: run a command with only a local allowlist; block + log everything else; sign an attestation.
# Env: SILENT_ALLOW_EXTRA="ip1,host2" extra allowed hosts (e.g. the host Ollama IP), SILENT_OUT dir (default $PWD),
#      SILENT_PORT proxy port (default 8090), SILENT_KEY signing key path.
#      SILENT_MODE=observe (set by watch.sh): log and forward everything, block nothing; print a host table; names default to
#      watch.requests.jsonl / watch.attestation.dsse.json. If SILENT_PORT is busy the next free port is used.
set -u
MODE="${SILENT_MODE-silent}"
case "$MODE" in silent|observe) ;; *) echo "SILENT_MODE must be silent or observe, got '$MODE'" >&2; exit 2 ;; esac
case "${1:-}" in
  --install-deps|--check)
    export PATH="$HOME/.stillherd-venv/bin:$HOME/.local/bin:$PATH"
    case "$0" in */*) _d="${0%/*}" ;; *) _d=. ;; esac
    . "$_d/deps.sh"; echo "stillherd dependency check ($(stillherd_os)); install commands are only printed, nothing is run:"
    stillherd_preflight report; exit $? ;;
esac
[ $# -ge 1 ] || { echo "usage: $([ "$MODE" = observe ] && echo watch || echo silent).sh <cmd...>" >&2; exit 2; }
case "$0" in */*) _d="${0%/*}" ;; *) _d=. ;; esac
HERE="$(cd "$_d" && pwd)"  # no dirname: still works when PATH is stripped
export PATH="$HOME/.stillherd-venv/bin:$HOME/.local/bin:$PATH"
. "$HERE/deps.sh"
stillherd_preflight quiet || { echo "Run 'bash stillherd watch --install-deps' to see every install command for this machine (it only prints them)." >&2; exit 1; }
PY="$SH_PY"
command -v "$1" >/dev/null 2>&1 || [ -x "$1" ] || { echo "command not found: $1" >&2; exit 127; }
OUT="${SILENT_OUT:-$PWD}"; PORT="${SILENT_PORT:-8090}"
[ -d "$OUT" ] && [ -w "$OUT" ] || { echo "cannot write to $OUT: cd to a writable folder or set SILENT_OUT=/writable/dir" >&2; exit 1; }
LOCK="$OUT/.$([ "$MODE" = observe ] && echo watch || echo silent).pid"
if [ -z "${SILENT_LOGNAME:-}" ] && [ -f "$LOCK" ] && kill -0 "$(cat "$LOCK" 2>/dev/null)" 2>/dev/null; then
  if [ "$MODE" = observe ]; then
    SILENT_LOGNAME="watch.$$.requests.jsonl"; SILENT_ATTNAME="watch.$$.attestation.dsse.json"
    echo "another watch is running in this folder; writing watch.$$.* instead" >&2
  else
    SILENT_LOGNAME="silent.$$.log.jsonl"; SILENT_ATTNAME="attestation.$$.dsse.json"
    echo "another silent run is running in this folder; writing silent.$$.* instead" >&2
  fi
fi
echo $$ > "$LOCK"
PORT0=$PORT
for _ in $(seq 1 50); do  # port busy: take the next free one (checked by binding, then released)
  "$PY" -I -c 'import socket,sys;s=socket.socket();s.bind(("127.0.0.1",int(sys.argv[1])))' "$PORT" 2>/dev/null && break
  [ -n "${SILENT_PORT_NOTE:-}" ] || echo "port $PORT busy, trying the next one" >&2; SILENT_PORT_NOTE=1; PORT=$((PORT+1))
done
"$PY" -I -c 'import socket,sys;s=socket.socket();s.bind(("127.0.0.1",int(sys.argv[1])))' "$PORT" 2>/dev/null || { echo "no free port from $PORT0 to $PORT: free one or set SILENT_PORT=<free port>" >&2; exit 1; }
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }
if [ "$MODE" = observe ]; then
  LOG="$OUT/${SILENT_LOGNAME:-watch.requests.jsonl}"; ATT="$OUT/${SILENT_ATTNAME:-watch.attestation.dsse.json}"
  ALLOW=""; ADDON="$HERE/../egress/log_requests.py"; ADDON_ENV=("EGRESS_OUT=$(native "$LOG")" "EGRESS_TOOL=watch" "EGRESS_STRIP_QUERY=1")
else
  LOG="$OUT/${SILENT_LOGNAME:-silent.log.jsonl}"; ATT="$OUT/${SILENT_ATTNAME:-attestation.dsse.json}"
  ALLOW="$("$PY" -I "$HERE/allowlist.py" normalize-list "127.0.0.1,localhost,::1${SILENT_ALLOW_EXTRA:+,$SILENT_ALLOW_EXTRA}")" || exit 2
  ADDON="$HERE/block_addon.py"; ADDON_ENV=("SILENT_LOG=$(native "$LOG")" "SILENT_ALLOW=$ALLOW")
fi
: > "$LOG"
CA="$HOME/.mitmproxy/mitmproxy-ca-cert.pem"
env "${ADDON_ENV[@]}" \
  mitmdump --listen-host "${SILENT_LISTEN:-127.0.0.1}" --listen-port "$PORT" -q -s "$(native "$ADDON")" &
MP=$!
stop_proxy() {
  [ "$(cat "$LOCK" 2>/dev/null)" = "$$" ] && rm -f "$LOCK"
  kill "$MP" 2>/dev/null
  command -v taskkill >/dev/null 2>&1 && taskkill //F //T //PID "$(cat /proc/$MP/winpid 2>/dev/null)" >/dev/null 2>&1
  true
}
trap stop_proxy EXIT
READY=0
for i in $(seq 1 30); do
  kill -0 "$MP" 2>/dev/null || { echo "the local proxy (mitmdump) exited at startup; run 'mitmdump --listen-port $PORT' to see why" >&2; exit 1; }
  (echo > /dev/tcp/127.0.0.1/$PORT) 2>/dev/null && [ -f "$CA" ] && { READY=1; break; }
  sleep 1
done
[ $READY -eq 1 ] || { echo "the local proxy did not become ready on 127.0.0.1:$PORT within 30 s (CA file expected at $CA)" >&2; exit 1; }
[ "$MODE" = observe ] && echo "watch: observing '$1' through 127.0.0.1:$PORT (nothing is blocked)" >&2
export HTTP_PROXY="http://127.0.0.1:$PORT" HTTPS_PROXY="http://127.0.0.1:$PORT"
export http_proxy="$HTTP_PROXY" https_proxy="$HTTPS_PROXY" NO_PROXY="" no_proxy=""
export NODE_EXTRA_CA_CERTS="$(native "$CA")" SSL_CERT_FILE="$(native "$CA")" REQUESTS_CA_BUNDLE="$(native "$CA")" CURL_CA_BUNDLE="$(native "$CA")"
# liveness: the proxy must be alive AND accepting for the whole run; a background sampler (my own pid only) marks the first failure
DEADMARK="$OUT/.proxy-dead.$$"; rm -f "$DEADMARK"
proxy_ok() { kill -0 "$MP" 2>/dev/null && (echo > /dev/tcp/127.0.0.1/$PORT) 2>/dev/null; }
( while sleep 1; do proxy_ok || { : > "$DEADMARK"; exit 0; }; done ) &
WP=$!
export SILENT_PROXY_PID="$MP"  # exported so tests can stop the proxy mid-run
STARTED="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
trap ':' INT  # Ctrl-C stops the wrapped command; the table and attestation are still produced
"$@"; RC=$?
proxy_ok || : > "$DEADMARK"   # checked immediately after the command returns, before teardown
kill "$WP" 2>/dev/null
DEAD=0; [ -f "$DEADMARK" ] && DEAD=1; rm -f "$DEADMARK"
ENDED="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
sleep 1
stop_proxy
export SILENT_PROXY_ALIVE=$([ $DEAD -eq 0 ] && echo 1 || echo 0)
if [ $DEAD -eq 1 ]; then
  echo >&2; echo "the local proxy stopped during the run: traffic after that point was neither blocked nor recorded (command exit code $RC)" >&2
fi
if [ "$MODE" = observe ]; then
  [ $DEAD -eq 1 ] || { echo; "$PY" "$HERE/../egress/watch_summary.py" "$(native "$LOG")"; echo; }
  AOUT="$(SILENT_MODE=observe "$PY" "$HERE/attest.py" "$(native "$LOG")" "$(native "$ATT")" "$STARTED" "$ENDED" "$RC" "$ALLOW" -- "$@")" \
    || echo "watch: attestation not written (see the error above; if python 'cryptography' is missing: bash stillherd watch --install-deps). The log and table above are still valid." >&2
  printf '%s\n' "$AOUT" | grep -v '^full keyid:'
  KID="$(printf '%s\n' "$AOUT" | sed -n 's/^full keyid: //p')"
  [ -n "$KID" ] && printf 'check:  bash %q %q %s\n' "$HERE/verify.sh" "$ATT" "$KID"
  echo "log:    $LOG"
  [ $DEAD -eq 1 ] && exit 9
  exit $RC
fi
[ $DEAD -eq 1 ] || { echo; "$PY" "$HERE/block_summary.py" "$(native "$LOG")" "$RC" "$ALLOW"; echo; }
AOUT="$("$PY" "$HERE/attest.py" "$(native "$LOG")" "$(native "$ATT")" "$STARTED" "$ENDED" "$RC" "$ALLOW" -- "$@")" || exit 1
printf '%s\n' "$AOUT" | grep -v '^full keyid:'
KID="$(printf '%s\n' "$AOUT" | sed -n 's/^full keyid: //p')"
[ -n "$KID" ] && printf 'check:  bash %q %q %s\n' "$HERE/verify.sh" "$ATT" "$KID"
[ $DEAD -eq 1 ] && exit 9
exit $RC
