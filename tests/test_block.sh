#!/usr/bin/env bash
# stillherd block: allowlist semantics and bypass attempts, output, signed allowlist, verify wrapper, argument errors.
# Needs mitmdump (skips with a message otherwise). Local test servers only; refused hosts are never contacted.
# Usage: bash tests/test_block.sh
HERE="$(cd "$(dirname "$0")/.." && pwd)"
PY=python3; command -v python3 >/dev/null 2>&1 || PY=python
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0; skip=0
ok() { pass=$((pass+1)); echo "ok   $1"; }
bad() { fail=$((fail+1)); echo "FAIL $1"; }
export SILENT_KEY="$T/k.pem"
export PATH="$HOME/.stillherd-venv/bin:$HOME/.local/bin:$PATH"
freeport() { "$PY" -I -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])'; }
dec() { "$PY" -I -c 'import json,base64,sys;print(base64.b64decode(json.load(open(sys.argv[1]))["payload"]).decode())' "$1"; }
keyid() { "$PY" -I -c 'import json,sys;print(json.load(open(sys.argv[1]))["signatures"][0]["keyid"])' "$1"; }
command -v mitmdump >/dev/null 2>&1 || { echo "skip: mitmdump not installed (bash stillherd watch --install-deps); nothing run"; exit 0; }

# ---- the three small fixes ---------------------------------------------------------------------------------------
# (a) verify.sh keeps the verifier's error text on stderr
printf '{"host":"example.invalid","path":"","ts":1.0,"action":"blocked","bytes":0}\n' > "$T/silent.log.jsonl"
SILENT_KEY="$T/k.pem" "$PY" "$HERE/silent/attest.py" "$T/silent.log.jsonl" "$T/a.dsse.json" 2026-01-01T00:00:00Z 2026-01-01T00:00:05Z 0 127.0.0.1 -- true >/dev/null
KID="$(keyid "$T/a.dsse.json")"; WRONG="$(printf '%064d' 1)"
o="$(bash "$HERE/silent/verify.sh" "$T/a.dsse.json" "$WRONG" 2>/dev/null)"; e="$(bash "$HERE/silent/verify.sh" "$T/a.dsse.json" "$WRONG" 2>&1 >/dev/null)"
case "$o" in *INVALID*) bad "(a) INVALID text went to stdout: $o" ;; *) printf '%s' "$e" | grep -q INVALID && ok "(a) verifier error text stays on stderr" || bad "(a) no INVALID on stderr: $e" ;; esac
# (b) python cryptography is required in block/silent mode, before the command runs (optional only for watch)
mkdir -p "$T/fakebin"; REAL="$(command -v "$PY")"
printf '#!/usr/bin/env bash\ncase "$*" in *"import cryptography"*) exit 1 ;; esac\nexec "%s" "$@"\n' "$REAL" > "$T/fakebin/python3"; chmod +x "$T/fakebin/python3"
MD="$(dirname "$(command -v mitmdump)")"; mkdir -p "$T/fh"
rm -f "$T/ran"; out="$(HOME="$T/fh" PATH="$T/fakebin:$MD:$PATH" SILENT_OUT="$T" bash "$HERE/silent/silent.sh" touch "$T/ran" 2>&1)"; rc=$?
[ $rc -eq 1 ] && [ ! -f "$T/ran" ] && printf '%s' "$out" | grep -q "cryptography.*required" && printf '%s' "$out" | grep -q "install:" && ok "(b) silent mode: missing cryptography refused before the command runs, install line printed" || bad "(b) rc=$rc ran=$([ -f "$T/ran" ] && echo yes || echo no) $out"
( . "$HERE/silent/deps.sh"; PATH="$T/fakebin:$PATH" SILENT_MODE=observe stillherd_preflight quiet 2>/dev/null ) && ok "(b) watch mode: missing cryptography is only a warning" || bad "(b) observe preflight failed"
# (c) the printed check line survives a double quote, dollar and backtick in the path
case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) D="$T/a b\$c" ;; *) D="$T/a\"b \$c\`d" ;; esac; mkdir -p "$D"  # Windows: no double quote in file names, and MSYS leaves /tmp paths with a backtick unconverted for python
out="$(SILENT_OUT="$D" SILENT_PORT="$(freeport)" bash "$HERE/stillherd" watch true 2>&1)"
CHECK="$(printf '%s\n' "$out" | sed -n 's/^check:  //p')"
[ -n "$CHECK" ] && chk="$(eval "$CHECK" 2>&1)" && printf '%s' "$chk" | grep -q "^OK" && ok "(c) check line with dollar, backtick, space (and a double quote where the OS allows it) in the path verifies when pasted" || bad "(c) check line: $CHECK => $chk"

# ---- allowlist unit cases (no proxy) -------------------------------------------------------------------------------
AL="$HERE/silent/allowlist.py"
m() { "$PY" -I "$AL" match "$@" >/dev/null 2>&1; }          # m CSV HOST [PORT] -> allowed?
yes_() { m "$@" && ok "allowlist allows: $*" || bad "allowlist should allow: $*"; }
no_() { m "$@" && bad "allowlist must refuse: $*" || ok "allowlist refuses: $*"; }
yes_ "api.example.com" API.Example.COM 443          # case-insensitive
yes_ "api.example.com" "api.example.com." 443       # trailing dot
yes_ "api.example.com:443" api.example.com 443
no_  "api.example.com:443" api.example.com 8443     # port mismatch
no_  "api.example.com:443" api.example.com          # port unknown: fail closed
yes_ "api.example.com" api.example.com 8443         # no port in the entry: any port
no_  "api.example.com" 93.184.216.34 443            # the IP literal of an allowed name is not allowed
no_  "93.184.216.34" api.example.com 443            # nor the name of an allowed IP
yes_ "*.example.com" a.example.com 443
yes_ "*.example.com" a.b.example.com 443
no_  "*.example.com" example.com 443                # apex is not a subdomain
no_  "*.example.com" evilexample.com 443
no_  "*.example.com" example.com.evil.com 443
no_  "*.example.com" "example.com@evil.com" 443
yes_ "127.0.0.1,localhost,::1" "[::1]" 80           # default loopback, IPv6 bracket form
yes_ "127.0.0.1,localhost,::1" 0:0:0:0:0:0:0:1 80   # IPv6 long form
yes_ "127.0.0.1,localhost,::1" LOCALHOST. 80
no_  "127.0.0.1,localhost,::1" 127.0.0.2 80         # other loopback addresses are not on the default list
no_  "127.0.0.1,localhost,::1" "::ffff:127.0.0.1" 80
for bad_entry in "*" "*.com" "*example.com" "a*.example.com" "http://example.com" "user@example.com" "example.com/path" "exa mple.com" "example.com:99999" "example.com:abc" "[::1" "*.1.2.3.4"; do
  "$PY" -I "$AL" normalize-list "$bad_entry,api.example.com" >/dev/null 2>&1; rc=$?
  [ $rc -eq 2 ] && ok "allowlist rejects entry: $bad_entry" || bad "allowlist accepted bad entry $bad_entry (rc=$rc)"
done
printf '\xef\xbb\xbf# proxy list\r\n\r\n  API.example.com   # trailing comment\r\n*.Example.org\r\nhost.test:8443\r\n' > "$T/allow.txt"
got="$("$PY" -I "$AL" read-file "$T/allow.txt" 2>&1)"
[ "$got" = "api.example.com,*.example.org,host.test:8443" ] && ok "allow-file: comments, blank lines, CRLF, spaces and a BOM are handled" || bad "allow-file parse: $got"
printf 'ok.example.com\n*\n' > "$T/allow_bad.txt"
"$PY" -I "$AL" read-file "$T/allow_bad.txt" 2>&1 | grep -q "line 2" && ok "allow-file: a bad line is reported with its line number" || bad "allow-file bad line message"

# ---- CLI argument errors (no proxy needed) -----------------------------------------------------------------------
cli() { out="$(bash "$HERE/stillherd" block "$@" 2>&1)"; rc=$?; }
cli --allow x.example.com bash -c true;      [ $rc -eq 2 ] && printf '%s' "$out" | grep -q "expected --" && ok "block without -- is refused with a message (rc 2)" || bad "missing -- rc=$rc $out"
cli --allow x.example.com;                   [ $rc -eq 2 ] && printf '%s' "$out" | grep -q "missing --" && ok "block with no command and no -- is refused" || bad "no -- rc=$rc $out"
cli --allow x.example.com --;                [ $rc -eq 2 ] && printf '%s' "$out" | grep -q "missing command" && ok "block with -- but no command is refused" || bad "no command rc=$rc $out"
cli --allow "" -- true;                      [ $rc -eq 2 ] && printf '%s' "$out" | grep -qi "empty" && ok "block --allow with an empty value is refused" || bad "empty allow rc=$rc $out"
cli --allow "*" -- true;                     [ $rc -eq 2 ] && printf '%s' "$out" | grep -q "bare" && ok "block --allow star is refused" || bad "star allow rc=$rc $out"
cli --allow "*.com" -- true;                 [ $rc -eq 2 ] && ok "block --allow *.com is refused (one label is too broad)" || bad "*.com rc=$rc $out"
cli --allow-file "$T/nonexistent" -- true;   [ $rc -eq 2 ] && printf '%s' "$out" | grep -q "cannot read" && ok "block --allow-file with a missing file is refused" || bad "missing file rc=$rc $out"
cli --allow a.example.com,b.example.com -- true; [ $rc -eq 2 ] && ok "block --allow with a comma list is refused (one host per flag)" || bad "comma rc=$rc $out"
cli --allow;                                 [ $rc -eq 2 ] && ok "block --allow with no value is refused" || bad "bare --allow rc=$rc $out"
out="$(bash "$HERE/stillherd" 2>&1)"
printf '%s' "$out" | head -4 | grep -q "watch" && printf '%s' "$out" | grep -q "block" && printf '%s' "$out" | grep -q "verify" && ! printf '%s' "$out" | grep -q "CPU leases" && ok "stillherd with no arguments prints usage (watch, block, verify), not the status panel" || bad "no-arg usage: $out"
bash "$HERE/stillherd" status 2>&1 | grep -q "CPU leases" && ok "stillherd status still prints the status panel" || bad "status panel missing"

# ---- proxy-level: bypass attempts against a real block run ---------------------------------------------------------
cat > "$T/srv.py" <<'EOF'
import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.startswith("/redir"):
            self.send_response(302); self.send_header("Location", "http://redirect-target.test/landed"); self.end_headers(); return
        self.send_response(200); self.send_header("Content-Length", "2"); self.end_headers(); self.wfile.write(b"ok")
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
EOF
PA="$(freeport)"; PB="$(freeport)"
"$PY" "$T/srv.py" "$PA" & S1=$!; "$PY" "$T/srv.py" "$PB" & S2=$!
sleep 1
mkdir -p "$T/o"; : > "$T/codes.txt"
cat > "$T/reqs.sh" <<EOF
c() { printf '%s %s\n' "\$1" "\$(shift; curl -s -o /dev/null -w '%{http_code}' --max-time 8 "\$@")" >> "$T/codes.txt"; }
c allowed_port        http://127.0.0.1:$PA/ok
c port_mismatch       http://port-test.test:9090/ok
c port_match          http://port-test.test:8080/ok
c upper_localhost     http://LOCALHOST:$PA/ok
c trailing_dot        http://localhost.:$PA/ok
c v6_long_form        "http://[0:0:0:0:0:0:0:1]:$PA/ok"
c other_loopback      http://127.0.0.2:$PA/ok
c ip_of_name          http://93.184.216.34/
c userinfo_refused    http://127.0.0.1:$PA@evil-userinfo.test/
c userinfo_allowed    http://evil-userinfo2.test@127.0.0.1:$PA/ok
c hostheader_evil     http://127.0.0.1:$PA/ok -H "Host: evil-hostheader.test"
c reqline_evil_hdr_ok http://evil-reqline.test/ -H "Host: localhost"
c tunnel_hdr_evil     --proxytunnel http://127.0.0.1:$PA/ok -H "Host: evil-tunnel.test"
c redirect            -L http://127.0.0.1:$PA/redir
c wildcard_ok         http://sub.example-wild.test/
c wildcard_apex       http://example-wild.test/
c wildcard_evil       http://evilexample-wild.test/
exit 3
EOF
SILENT_OUT="$T/o" SILENT_PORT="$(freeport)" bash "$HERE/stillherd" block --allow "127.0.0.1:$PA" --allow "*.example-wild.test" --allow "port-test.test:8080" --allow-file "$T/allow.txt" -- bash "$T/reqs.sh" > "$T/block.out" 2>&1; BRC=$?
kill $S1 $S2 2>/dev/null
[ $BRC -eq 3 ] && ok "block passes the wrapped command's exit code through (3)" || bad "block rc=$BRC"
code() { awk -v k="$1" '$1==k{print $2}' "$T/codes.txt"; }
expect() { [ "$(code "$1")" = "$2" ] && ok "bypass attempt $1: HTTP $2" || bad "bypass attempt $1: got $(code "$1"), want $2"; }
expect allowed_port 200
expect port_mismatch 403
expect upper_localhost 200
[ "$(code trailing_dot)" != "403" ] && [ -n "$(code trailing_dot)" ] && ok "bypass attempt trailing_dot: not refused (the name resolves differently per OS, so 200 or 502)" || bad "trailing_dot: $(code trailing_dot)"
expect other_loopback 403
expect ip_of_name 403
expect userinfo_refused 403
expect userinfo_allowed 200
expect hostheader_evil 403
expect reqline_evil_hdr_ok 403
expect tunnel_hdr_evil 403
expect wildcard_apex 403
expect wildcard_evil 403
LOGF="$T/o/silent.log.jsonl"
rowhas() { "$PY" -I -c 'import json,sys
rows=[json.loads(l) for l in open(sys.argv[1]) if l.strip()]
host,action=sys.argv[2],sys.argv[3]
sys.exit(0 if any(r["host"]==host and r["action"]==action for r in rows) else 1)' "$LOGF" "$1" "$2"; }
rowhas "port-test.test" allowed && rowhas "port-test.test" blocked && ok "host:port allow: the listed port is allowed and another port is refused" || bad "port rows"
rowhas "::1" allowed && ok "IPv6 long form is logged as ::1 and allowed" || bad "no allowed ::1 row"
rowhas "evil-hostheader.test" blocked && ok "Host-header mismatch is logged against the refused name" || bad "hostheader row"
rowhas "evil-reqline.test" blocked && ok "request-line host with an allowed Host header is refused" || bad "reqline row"
rowhas "redirect-target.test" blocked && rowhas "127.0.0.1" allowed && ok "redirect from an allowed host to a refused host: the second hop is refused" || bad "redirect rows"
rowhas "sub.example-wild.test" allowed && ok "wildcard star-dot-domain allows a subdomain" || bad "wildcard subdomain row"
grep -q '"host": "93.184.216.34".*"action": "allowed"\|"action": "allowed".*"host": "93.184.216.34"' "$LOGF" && bad "IP literal was allowed" || ok "no allowed row for the IP literal of a name"

# ---- output, signed allowlist, verify ----------------------------------------------------------------------------
BO="$T/block.out"
grep -q "^allowed hosts (requests):" "$BO" && grep -q "^refused hosts (attempts):" "$BO" && grep -q "^request bytes sent to non-local hosts: 0" "$BO" && ok "end-of-run summary lists allowed hosts, refused hosts and bytes to non-local hosts" || bad "summary missing: $(head -c 600 "$BO")"
grep -q "refused hosts may be why the command failed; to allow one: --allow HOST" "$BO" && ok "failed command with refused hosts: one hint line" || bad "failed-command hint missing"
"$PY" -I -c 'import sys
lines=open(sys.argv[1],encoding="utf-8").read().split("\n")
i=next(k for k,l in enumerate(lines) if l.startswith("allowed hosts"))
j=next(k for k,l in enumerate(lines) if l.startswith("refused hosts may be"))
bad=[l for l in lines[i:j+1] if len(l)>80]
sys.exit(1 if bad else 0)' "$BO" && ok "summary fits in 80 columns" || bad "summary line longer than 80 columns"
CHK="$(sed -n 's/^check:  //p' "$BO")"
[ -n "$CHK" ] && vout="$(eval "$CHK --require-mode silent" 2>&1)" ; vrc=$?
printf '%s' "$vout" | grep -q "^allowed: .*api.example.com" && printf '%s' "$vout" | grep -q "127.0.0.1" && printf '%s' "$vout" | grep -q "\*.example.org" && printf '%s' "$vout" | grep -q "127.0.0.1:$PA" && ok "verify prints the enforced allowlist (defaults, --allow, --allow-file)" || bad "allowed line: $vout"
printf '%s' "$vout" | grep -q "^OK" && ok "block attestation verifies with --require-mode silent" || bad "block verify rc=$vrc: $vout"
dec "$T/o/attestation.dsse.json" > "$T/o/payload.json"
"$PY" -I -c 'import json,sys
p=json.load(open(sys.argv[1]))["predicate"]
a=p["allowlist"]
need=["127.0.0.1","::1","localhost","*.example-wild.test","port-test.test:8080","api.example.com","*.example.org","host.test:8443",sys.argv[2]]
sys.exit(0 if all(x in a for x in need) and p["proxy_saw_traffic"] is True and p["mode"]=="silent" else 1)' "$T/o/payload.json" "127.0.0.1:$PA" && ok "signed allowlist equals what was enforced (canonical entries) and proxy_saw_traffic is true" || bad "payload allowlist: $(head -c 500 "$T/o/payload.json")"
bash "$HERE/stillherd" verify "$T/o/attestation.dsse.json" "$(keyid "$T/o/attestation.dsse.json")" 2>&1 | grep -q "^OK" && ok "stillherd verify wraps verify.sh" || bad "stillherd verify"

# ---- a command that ignores the proxy: must not read as 'nothing was sent' ------------------------------------------
mkdir -p "$T/ig"
SILENT_OUT="$T/ig" SILENT_PORT="$(freeport)" bash "$HERE/stillherd" block -- "$PY" -c 'import urllib.request as u; print("status", u.build_opener(u.ProxyHandler({})).open("http://127.0.0.1:%s/ok" % __import__("sys").argv[1], timeout=8).status)' "$PA" > "$T/ig.out" 2>&1
grep -q "no traffic reached the proxy: the command may ignore proxy settings" "$T/ig.out" && grep -q "NOT 'nothing was sent'" "$T/ig.out" && ok "ignoring the proxy: block prints the not-seen warning" || bad "ignore warning: $(head -c 500 "$T/ig.out")"
dec "$T/ig/attestation.dsse.json" | "$PY" -I -c 'import json,sys;p=json.loads(sys.stdin.read())["predicate"];sys.exit(0 if p["proxy_saw_traffic"] is False else 1)' && ok "silent attestation records proxy_saw_traffic false" || bad "proxy_saw_traffic not false"
bash "$HERE/silent/verify.sh" "$T/ig/attestation.dsse.json" "$(keyid "$T/ig/attestation.dsse.json")" 2>&1 | grep -q "^OK" && ok "that attestation still verifies (a record, with the warning flag set)" || bad "ignore attestation verify"

# ---- Ctrl-C: the wrapped command stops, the summary and the signed file are still produced ----------------------------
mkdir -p "$T/cc"
"$PY" -I - "$HERE" "$T/cc" "$(freeport)" > "$T/cc.out" 2>&1 <<'EOF'
import os, signal, subprocess, sys, time
here, out, port = sys.argv[1:4]
env = dict(os.environ, SILENT_OUT=out, SILENT_PORT=port)
p = subprocess.Popen(["bash", here + "/stillherd", "block", "--", "sleep", "30"], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env=env, start_new_session=(os.name != "nt"), creationflags=(subprocess.CREATE_NEW_PROCESS_GROUP if os.name == "nt" else 0))
time.sleep(8)
if os.name == "nt":
    print("SKIP-NT"); p.kill(); sys.exit(0)
os.killpg(p.pid, signal.SIGINT)
try:
    o = p.communicate(timeout=25)[0]
except Exception as e:
    os.killpg(p.pid, signal.SIGKILL); o = "HUNG %r" % e
print(o[-700:]); print("rc", p.returncode)
EOF
if grep -q "SKIP-NT" "$T/cc.out"; then skip=$((skip+1)); echo "skip: Ctrl-C needs POSIX process groups (real run: stranger rounds on Linux); NOT counted as passed"
else grep -q "^rc 130" "$T/cc.out" && grep -q "request bytes sent to non-local hosts\|no traffic reached the proxy" "$T/cc.out" && [ -f "$T/cc/attestation.dsse.json" ] && ok "Ctrl-C: rc 130, summary printed, signed file written" || bad "ctrl-c: $(tail -c 500 "$T/cc.out")"; fi

# ---- two block runs at once in one folder ---------------------------------------------------------------------------
mkdir -p "$T/two"
( SILENT_OUT="$T/two" SILENT_PORT="$(freeport)" bash "$HERE/stillherd" block -- sleep 9 >/dev/null 2>&1 ) & FIRST=$!
sleep 5
out="$(SILENT_OUT="$T/two" SILENT_PORT="$(freeport)" bash "$HERE/stillherd" block -- true 2>&1)"
wait $FIRST
printf '%s' "$out" | grep -q "another silent run is running in this folder" && ls "$T/two"/silent.*.log.jsonl >/dev/null 2>&1 && ls "$T/two"/attestation.*.dsse.json >/dev/null 2>&1 && [ -f "$T/two/attestation.dsse.json" ] && ok "two block runs in one folder: the second writes its own files" || bad "two runs: $out $(ls "$T/two")"
for f in "$T/two"/attestation*.dsse.json; do bash "$HERE/silent/verify.sh" "$f" "$(keyid "$f")" 2>&1 | grep -q "^OK" || bad "two runs: $f does not verify"; done

# ---- PowerShell entry point: block, with PowerShell swallowing the first -- -----------------------------------------
if command -v powershell.exe >/dev/null 2>&1 && [ -f "$HERE/stillherd.ps1" ]; then
  PSW="$(cygpath -w "$HERE/stillherd.ps1" 2>/dev/null || echo "$HERE/stillherd.ps1")"; mkdir -p "$T/ps"; printf "exit 4
" > "$T/exit4.sh"
  SILENT_OUT="$T/ps" SILENT_PORT="$(freeport)" powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$PSW" block --allow api.example.com -- bash "$(cygpath -m "$T/exit4.sh" 2>/dev/null || echo "$T/exit4.sh")" >/dev/null 2>&1; prc=$?
  [ $prc -eq 4 ] && [ -f "$T/ps/attestation.dsse.json" ] && ok "stillherd.ps1 block: allowlist options, -- handling and exit code (4) pass through" || bad "ps1 block rc=$prc $(ls "$T/ps")"
  "$PY" -I -c 'import json,base64,sys;p=json.loads(base64.b64decode(json.load(open(sys.argv[1]))["payload"]))["predicate"];sys.exit(0 if "api.example.com" in p["allowlist"] else 1)' "$T/ps/attestation.dsse.json" && ok "stillherd.ps1 block: --allow reached the signed allowlist" || bad "ps1 allowlist"
else skip=$((skip+1)); echo "skip: no powershell.exe (stillherd.ps1 block not run); NOT counted as passed"; fi

echo "$pass passed, $fail failed, $skip skipped"; [ $fail -eq 0 ]
