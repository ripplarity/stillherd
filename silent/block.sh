#!/usr/bin/env bash
# block.sh [--allow HOST]... [--allow-file FILE] -- <cmd...>
# Run a command with only loopback (127.0.0.1, localhost, ::1) plus the hosts you allow. Everything else is refused
# and logged; the run ends with a summary and a signed attestation that records the allowlist as enforced.
# HOST: name, name:port, *.domain (subdomains only), IPv4/IPv6 literal. No bare *.  Same engine as silent.sh.
case "$0" in */*) _d="${0%/*}" ;; *) _d=. ;; esac
HERE="$(cd "$_d" && pwd)"
usage() {
  cat >&2 <<'EOF'
usage: stillherd block [--allow HOST]... [--allow-file FILE] -- <cmd...>
  --allow HOST       also allow HOST (name, name:port, *.example.com, IP); repeatable
  --allow-file FILE  one HOST per line; # comments and blank lines are fine
  --install-deps     print how to install what is missing (nothing is run)
Only loopback is allowed by default. The command goes after --.
EOF
  exit "${1:-2}"
}
case "${1:-}" in --install-deps|--check) SILENT_MODE=silent exec bash "$HERE/silent.sh" "$1" ;; -h|--help) usage 0 ;; esac
ALLOWS=(); FILES=(); GOT_SEP=0
while [ $# -gt 0 ]; do
  case "$1" in
    --allow) [ $# -ge 2 ] || { echo "block: --allow needs a value" >&2; usage 2; }; ALLOWS+=("$2"); shift 2 ;;
    --allow=*) ALLOWS+=("${1#--allow=}"); shift ;;
    --allow-file) [ $# -ge 2 ] || { echo "block: --allow-file needs a file" >&2; usage 2; }; FILES+=("$2"); shift 2 ;;
    --allow-file=*) FILES+=("${1#--allow-file=}"); shift ;;
    --) shift; GOT_SEP=1; break ;;
    *) echo "block: expected -- before the command, got '$1'" >&2; usage 2 ;;
  esac
done
[ $GOT_SEP -eq 1 ] || { echo "block: missing -- (put the command after it)" >&2; usage 2; }
[ $# -ge 1 ] || { echo "block: missing command after --" >&2; usage 2; }
PY=python3; command -v python3 >/dev/null 2>&1 || PY=python
command -v "$PY" >/dev/null 2>&1 || PY=""
CSV=""
if [ ${#ALLOWS[@]} -gt 0 ] || [ ${#FILES[@]} -gt 0 ]; then
  [ -n "$PY" ] || { . "$HERE/deps.sh"; echo "missing: python3 (required)" >&2; echo "  install: $(stillherd_hint python3)" >&2; exit 1; }
  for a in "${ALLOWS[@]}"; do
    case "$a" in *,*) echo "block: --allow takes one host per flag (no commas): '$a'" >&2; exit 2 ;; esac
    one="$("$PY" -I "$HERE/allowlist.py" normalize-list "$a")" || exit 2
    [ -n "$one" ] || { echo "block: --allow needs a host, got an empty value" >&2; exit 2; }
    CSV="$CSV${CSV:+,}$one"
  done
  for f in "${FILES[@]}"; do
    [ -r "$f" ] || { echo "block: cannot read allow-file: $f" >&2; exit 2; }
    one="$("$PY" -I -c 'import sys;sys.path.insert(0,sys.argv[1]);import allowlist
try: print(",".join(allowlist.read_file(sys.argv[2])))
except ValueError as e: print("allowlist: %s" % e, file=sys.stderr); sys.exit(2)' "$HERE" "$f")" || exit 2
    [ -z "$one" ] || CSV="$CSV${CSV:+,}$one"
  done
fi
SILENT_MODE=silent SILENT_ALLOW_EXTRA="$CSV" exec bash "$HERE/silent.sh" "$@"
