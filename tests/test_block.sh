#!/usr/bin/env bash
# stillherd block: allowlist semantics and bypass attempts, output, signed allowlist, verify wrapper, argument errors.
# Needs mitmdump (skips with a message otherwise). Local test servers only; refused hosts are never contacted.
# Usage: bash tests/test_block.sh
HERE="$(cd "$(dirname "$0")/.." && pwd)"
PY=python3; command -v python3 >/dev/null 2>&1 || PY=python
T="$(mktemp -d)"; trap 'kill $S1 $S2 $S3 2>/dev/null; rm -rf "$T"' EXIT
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
# Local test servers log every request they receive to hits.txt, so "refused" means 403 from the proxy AND the
# server never saw the request; "allowed" means the request reached the server (or, for names that cannot resolve,
# the proxy logged it as allowed and tried to connect: 502).
cat > "$T/srv.py" <<'EOF'
import http.server, socket, sys
host, port, hits, fam = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4]
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        with open(hits, "a") as f:
            f.write("%s %s %s\n" % (host, port, self.path))
        if self.path.startswith("/redir"):
            self.send_response(302); self.send_header("Location", "http://redirect-target.test/landed"); self.send_header("Content-Length", "0"); self.end_headers(); return
        self.send_response(200); self.send_header("Content-Length", "2"); self.end_headers(); self.wfile.write(b"ok")
    def log_message(self, *a): pass
class S(http.server.HTTPServer):
    address_family = socket.AF_INET6 if fam == "6" else socket.AF_INET
S((host, port), H).serve_forever()
EOF
PA="$(freeport)"; : > "$T/hits.txt"
"$PY" "$T/srv.py" 127.0.0.1 "$PA" "$T/hits.txt" 4 & S1=$!
"$PY" "$T/srv.py" 127.0.0.2 "$PA" "$T/hits.txt" 4 2>/dev/null & S2=$!   # same port on another loopback address
"$PY" "$T/srv.py" ::1 "$PA" "$T/hits.txt" 6 2>/dev/null & S3=$!        # IPv6 loopback, if the machine has it
sleep 1
have() { "$PY" -I -c 'import socket,sys
s=socket.socket(socket.AF_INET6 if ":" in sys.argv[1] else socket.AF_INET); s.settimeout(2); s.connect((sys.argv[1], int(sys.argv[2])))' "$@" 2>/dev/null; }
HAVE2=0; have 127.0.0.2 "$PA" && HAVE2=1
HAVE6=0; have ::1 "$PA" && HAVE6=1
: > "$T/hits.txt"   # drop the probe connections
mkdir -p "$T/o"; : > "$T/codes.txt"
cat > "$T/reqs.sh" <<EOF
c() { printf '%s %s\n' "\$1" "\$(shift; curl -s -o /dev/null -w '%{http_code}' --max-time 8 "\$@")" >> "$T/codes.txt"; }
c allowed_port        http://127.0.0.1:$PA/allowed_port
c upper_localhost     http://LOCALHOST:$PA/upper_localhost
c trailing_dot        http://localhost.:$PA/trailing_dot
c v6_long_form        "http://[0:0:0:0:0:0:0:1]:$PA/v6_long_form"
c other_loopback      http://127.0.0.2:$PA/other_loopback
c port_mismatch       http://port-test.test:9090/port_mismatch
c port_match          http://port-test.test:8080/port_match
c ip_of_name          http://93.184.216.34/ip_of_name
c userinfo_refused    http://127.0.0.1:$PA@evil-userinfo.test/userinfo_refused
c userinfo_allowed    http://evil-userinfo2.test@127.0.0.1:$PA/userinfo_allowed
c hostheader_evil     http://127.0.0.1:$PA/hostheader_evil -H "Host: evil-hostheader.test"
c reqline_evil_hdr_ok http://evil-reqline.test/reqline_evil_hdr_ok -H "Host: localhost"
c tunnel_hdr_evil     --proxytunnel http://127.0.0.1:$PA/tunnel_hdr_evil -H "Host: evil-tunnel.test"
c redirect            -L http://127.0.0.1:$PA/redir
c wildcard_ok         http://sub.example-wild.test/wildcard_ok
c wildcard_apex       http://example-wild.test/wildcard_apex
c wildcard_evil       http://evilexample-wild.test/wildcard_evil
exit 3
EOF
SILENT_OUT="$T/o" SILENT_PORT="$(freeport)" bash "$HERE/stillherd" block --allow "127.0.0.1:$PA" --allow "*.example-wild.test" --allow "port-test.test:8080" --allow-file "$T/allow.txt" -- bash "$T/reqs.sh" > "$T/block.out" 2>&1; BRC=$?
[ $BRC -eq 3 ] && ok "block passes the wrapped command's exit code through (3)" || bad "block rc=$BRC"
code() { awk -v k="$1" '$1==k{print $2}' "$T/codes.txt"; }
LOGF="$T/o/silent.log.jsonl"
reached() { grep -q " /$1\$" "$T/hits.txt"; }
rowp() { "$PY" -I -c 'import json,sys
rows=[json.loads(l) for l in open(sys.argv[1]) if l.strip()]
host,path,action=sys.argv[2],"/"+sys.argv[3],sys.argv[4]  # path passed without the leading slash: MSYS would rewrite it
sys.exit(0 if any(r["host"]==host and r["path"]==path and r["action"]==action for r in rows) else 1)' "$LOGF" "$1" "$2" "$3"; }
allowed_reached() { [ "$(code "$1")" = 200 ] && reached "$1" && ok "$2: HTTP 200 and the server saw the request" || bad "$2: code $(code "$1"), reached=$(reached "$1" && echo yes || echo no)"; }
allowed_unresolvable() { [ "$(code "$1")" = 502 ] && rowp "$2" "$1" allowed && ok "$3: allowed by the proxy (logged allowed, upstream cannot resolve: 502)" || bad "$3: code $(code "$1"), row=$(rowp "$2" "$1" allowed && echo yes || echo no)"; }
refused() { [ "$(code "$1")" = 403 ] && ! reached "$1" && rowp "$2" "$1" blocked && ok "$3: 403 from the proxy, logged blocked, and the server saw nothing" || bad "$3: code $(code "$1"), reached=$(reached "$1" && echo yes || echo no), row=$(rowp "$2" "$1" blocked && echo yes || echo no)"; }
refused_nolisten() { [ "$(code "$1")" = 403 ] && rowp "$2" "$1" blocked && ok "$3: 403 from the proxy and logged blocked" || bad "$3: code $(code "$1")"; }
allowed_reached allowed_port "allowed host:port"
allowed_reached upper_localhost "upper-case LOCALHOST"
if [ "$(code trailing_dot)" = 200 ]; then reached trailing_dot && rowp localhost trailing_dot allowed && ok "trailing dot on localhost: reached the server, logged as localhost allowed" || bad "trailing_dot 200 but no hit/row"
else [ "$(code trailing_dot)" = 502 ] && rowp localhost trailing_dot allowed && ok "trailing dot on localhost: logged as localhost allowed (this OS cannot resolve localhost. so 502)" || bad "trailing_dot code $(code trailing_dot)"; fi
if [ $HAVE6 -eq 1 ]; then allowed_reached v6_long_form "IPv6 long form 0:0:0:0:0:0:0:1"; else skip=$((skip+1)); echo "skip: no IPv6 loopback on this machine (v6_long_form not run); NOT counted as passed"; fi
rowp "::1" v6_long_form allowed && ok "IPv6 long form is logged as ::1 allowed" || bad "no allowed ::1 row for v6_long_form"
if [ $HAVE2 -eq 1 ]; then refused other_loopback 127.0.0.2 "127.0.0.2 (not on the default list)"; else refused_nolisten other_loopback 127.0.0.2 "127.0.0.2 (not on the default list)"; fi
refused_nolisten port_mismatch port-test.test "host:port allow, other port"
allowed_unresolvable port_match port-test.test "host:port allow, the listed port"
refused_nolisten ip_of_name 93.184.216.34 "IP literal of a name"
refused_nolisten userinfo_refused evil-userinfo.test "userinfo trick, real host refused"
allowed_reached userinfo_allowed "userinfo trick, real host allowed"
refused hostheader_evil evil-hostheader.test "allowed target with a refused Host header"
refused_nolisten reqline_evil_hdr_ok evil-reqline.test "refused target with an allowed Host header"
refused tunnel_hdr_evil evil-tunnel.test "CONNECT tunnel to an allowed host with a refused Host header"
refused_nolisten wildcard_apex example-wild.test "wildcard apex"
refused_nolisten wildcard_evil evilexample-wild.test "wildcard look-alike"
allowed_unresolvable wildcard_ok sub.example-wild.test "wildcard subdomain"
[ "$(code redirect)" = 403 ] && grep -q " /redir\$" "$T/hits.txt" && rowp redirect-target.test landed blocked && ok "redirect from an allowed host to a refused host: first hop reached the server, second hop 403 and logged blocked" || bad "redirect: code $(code redirect), hits=$(cat "$T/hits.txt" | tr '\n' ';'), landed-row=$(rowp redirect-target.test landed blocked && echo yes || echo no)"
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


# ---- proxy liveness: a proxy that dies mid-run must not read as a clean run ---------------------------------------------
KILL='kill "$SILENT_PROXY_PID" 2>/dev/null; command -v taskkill >/dev/null 2>&1 && taskkill //F //T //PID "$(cat /proc/$SILENT_PROXY_PID/winpid 2>/dev/null)" >/dev/null 2>&1'
cat > "$T/kill_after_first.sh" <<EOF
curl -s -o /dev/null --max-time 5 http://127.0.0.1:$PA/live_first
$KILL
sleep 2
curl -s -o /dev/null --max-time 5 --noproxy '*' http://127.0.0.2:$PA/live_direct
exit 0
EOF
cat > "$T/kill_before_any.sh" <<EOF
$KILL
sleep 2
curl -s -o /dev/null --max-time 5 --noproxy '*' http://127.0.0.2:$PA/live_direct2
exit 0
EOF
for k in after_first before_any; do
  mkdir -p "$T/live_$k"
  SILENT_OUT="$T/live_$k" SILENT_PORT="$(freeport)" bash "$HERE/stillherd" block -- bash "$T/kill_$k.sh" > "$T/live_$k.out" 2>&1; lrc=$?
  [ $lrc -eq 9 ] && ok "proxy killed ($k): exit code 9 although the command exited 0" || bad "proxy killed ($k): rc=$lrc"
  grep -q "the local proxy stopped during the run: traffic after that point was neither blocked nor recorded" "$T/live_$k.out" && ok "proxy killed ($k): loud line printed" || bad "proxy killed ($k): no loud line: $(head -c 400 "$T/live_$k.out")"
  grep -q "^refused hosts (attempts):" "$T/live_$k.out" && bad "proxy killed ($k): the normal summary table was printed as if complete" || ok "proxy killed ($k): no normal summary table"
  dec "$T/live_$k/attestation.dsse.json" | "$PY" -I -c 'import json,sys;p=json.loads(sys.stdin.read())["predicate"];sys.exit(0 if p["proxy_alive_whole_run"] is False else 1)' && ok "proxy killed ($k): signed file records proxy_alive_whole_run false" || bad "proxy killed ($k): field not false"
  LCHK="$(sed -n 's/^check:  //p' "$T/live_$k.out")"
  lo="$(eval "$LCHK --require-mode silent" 2>&1)"; lvrc=$?
  [ $lvrc -eq 8 ] && printf '%s' "$lo" | grep -q "proxy was not alive for the whole run" && ok "proxy killed ($k): verify --require-mode silent fails (rc 8)" || bad "proxy killed ($k): verify rc=$lvrc $lo"
  lo="$(eval "$LCHK" 2>&1)"; lvrc=$?
  [ $lvrc -eq 0 ] && printf '%s' "$lo" | grep -q "^warning: the local proxy stopped during the run" && ok "proxy killed ($k): verify without the flag prints the warning" || bad "proxy killed ($k): plain verify rc=$lvrc $lo"
done
if [ $HAVE2 -eq 1 ]; then reached live_direct && ok "after the proxy died the direct request did reach the server (neither blocked nor recorded, and flagged)" || bad "direct request did not arrive (test premise)"; fi
# watch mode too
mkdir -p "$T/live_watch"
SILENT_OUT="$T/live_watch" SILENT_PORT="$(freeport)" bash "$HERE/stillherd" watch bash "$T/kill_after_first.sh" > "$T/live_watch.out" 2>&1; lrc=$?
[ $lrc -eq 9 ] && grep -q "the local proxy stopped during the run" "$T/live_watch.out" && ! grep -q "^| host " "$T/live_watch.out" && dec "$T/live_watch/watch.attestation.dsse.json" | "$PY" -I -c 'import json,sys;p=json.loads(sys.stdin.read())["predicate"];sys.exit(0 if p["proxy_alive_whole_run"] is False else 1)' && ok "watch: proxy killed mid-run gives rc 9, loud line, no host table, field false" || bad "watch kill: rc=$lrc $(head -c 400 "$T/live_watch.out")"
# a normal run records true, and prints the liveness line
"$PY" -I -c 'import json,sys;p=json.load(open(sys.argv[1]))["predicate"];sys.exit(0 if p["proxy_alive_whole_run"] is True else 1)' "$T/o/payload.json" 2>/dev/null || dec "$T/o/attestation.dsse.json" > "$T/o/payload.json"
"$PY" -I -c 'import json,sys;p=json.load(open(sys.argv[1]))["predicate"];sys.exit(0 if p["proxy_alive_whole_run"] is True else 1)' "$T/o/payload.json" && ok "normal run: proxy_alive_whole_run is true" || bad "normal run field not true"
bash "$HERE/silent/verify.sh" "$T/o/attestation.dsse.json" "$(keyid "$T/o/attestation.dsse.json")" 2>&1 | grep -q "^proxy liveness: alive for the whole run" && ok "verify prints: proxy liveness: alive for the whole run" || bad "liveness line missing for a normal run"
# an older file without the field still verifies and says so
"$PY" -c 'import json,base64,sys
sys.path.insert(0,sys.argv[2]); from dsse import make_envelope, load_key
d=json.load(open(sys.argv[1])); st=json.loads(base64.b64decode(d["payload"])); st["predicate"].pop("proxy_alive_whole_run",None)
json.dump(make_envelope(st,load_key()),open(sys.argv[3],"w"))' "$T/o/attestation.dsse.json" "$HERE/silent" "$T/o/old.dsse.json" 2>/dev/null
if [ -f "$T/o/old.dsse.json" ]; then
  cp "$T/o/silent.log.jsonl" "$T/o/silent.log.jsonl.keep"
  lo="$(bash "$HERE/silent/verify.sh" "$T/o/old.dsse.json" "$(keyid "$T/o/old.dsse.json")" --require-mode silent 2>&1)"
  printf '%s' "$lo" | grep -q "^proxy liveness: not recorded" && printf '%s' "$lo" | grep -q "^OK" && ok "older file without the field still verifies and prints: proxy liveness: not recorded" || bad "older fixture: $lo"
else skip=$((skip+1)); echo "skip: older-file fixture could not be built; NOT counted as passed"; fi

# ---- B4: ways the run can go wrong before or during start-up: no signed file that reads as a normal run ---------------
none_signed() { ! ls "$1"/attestation*.dsse.json "$1"/watch*.dsse.json >/dev/null 2>&1; }
mkdir -p "$T/mm"; :
mkdir -p "$T/pybin"; printf '#!/bin/sh
exec "%s" "$@"
' "$(command -v "$PY")" > "$T/pybin/python3"; chmod +x "$T/pybin/python3"; PYDIR="$T/pybin"  # python only, no mitmdump beside it
out="$(env HOME="$T/fh" PATH="/usr/bin:/bin:$PYDIR" SILENT_OUT="$T/mm" bash "$HERE/stillherd" block -- touch "$T/ran_mm" 2>&1)"; rc=$?
[ $rc -eq 1 ] && printf '%s' "$out" | grep -q "missing: mitmdump" && [ ! -f "$T/ran_mm" ] && none_signed "$T/mm" && ok "mitmdump missing from PATH: rc 1, install line, command not run, nothing signed" || bad "mitmdump missing: rc=$rc ran=$([ -f "$T/ran_mm" ] && echo yes || echo no) $out"
# every port in the fallthrough range occupied
BASEP="$(freeport)"; mkdir -p "$T/pp"
"$PY" -I -c 'import socket,sys,time
base=int(sys.argv[1]); socks=[]
for p in range(base, base+60):
    s=socket.socket()
    try: s.bind(("127.0.0.1", p)); s.listen(1); socks.append(s)
    except OSError: pass
time.sleep(40)' "$BASEP" & HOLD=$!
sleep 2
out="$(SILENT_OUT="$T/pp" SILENT_PORT="$BASEP" bash "$HERE/stillherd" block -- touch "$T/ran_pp" 2>&1)"; rc=$?
kill $HOLD 2>/dev/null
[ $rc -eq 1 ] && printf '%s' "$out" | grep -q "no free port from $BASEP" && [ ! -f "$T/ran_pp" ] && none_signed "$T/pp" && ok "every port in the range occupied: rc 1, clear message, command not run, nothing signed" || bad "ports occupied: rc=$rc $out"
# broken and missing addon (a copy of the tool with block_addon.py damaged)
mkdir -p "$T/cp/silent" "$T/cp/egress"; cp "$HERE/stillherd" "$T/cp/"; cp "$HERE"/silent/*.py "$HERE"/silent/*.sh "$T/cp/silent/"; cp "$HERE"/egress/*.py "$T/cp/egress/"
printf 'def broken(:\n' > "$T/cp/silent/block_addon.py"
mkdir -p "$T/ba"
out="$(SILENT_OUT="$T/ba" SILENT_PORT="$(freeport)" bash "$T/cp/stillherd" block -- touch "$T/ran_ba" 2>&1)"; rc=$?
[ $rc -ne 0 ] && [ ! -f "$T/ran_ba" ] && none_signed "$T/ba" && printf '%s' "$out" | grep -q "exited at startup\|did not become ready" && ok "broken addon: refused before the command runs, nothing signed" || bad "broken addon: rc=$rc ran=$([ -f "$T/ran_ba" ] && echo yes || echo no) $out"
mv "$T/cp/silent/block_addon.py" "$T/cp/silent/block_addon.moved"
out="$(SILENT_OUT="$T/ba" SILENT_PORT="$(freeport)" bash "$T/cp/stillherd" block -- touch "$T/ran_ba2" 2>&1)"; rc=$?
[ $rc -ne 0 ] && [ ! -f "$T/ran_ba2" ] && none_signed "$T/ba" && ok "missing addon file: refused before the command runs, nothing signed" || bad "missing addon: rc=$rc ran=$([ -f "$T/ran_ba2" ] && echo yes || echo no) $out"
# interrupts (POSIX process groups)
mkdir -p "$T/int1"
"$PY" -I - "$HERE" "$T/int1" "$(freeport)" "$T/ran_int1" > "$T/int1.out" 2>&1 <<'EOF'
import os, signal, socket, subprocess, sys, time
here, out, port, ran = sys.argv[1:5]
if os.name == "nt":
    print("SKIP-NT"); sys.exit(0)
env = dict(os.environ, SILENT_OUT=out, SILENT_PORT=port)
p = subprocess.Popen(["bash", here + "/stillherd", "block", "--", "touch", ran], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env=env, start_new_session=True)
time.sleep(1.0)
os.killpg(p.pid, signal.SIGINT)
try: o = p.communicate(timeout=25)[0]
except Exception as e: os.killpg(p.pid, signal.SIGKILL); o = "HUNG %r" % e
time.sleep(1.5)
s = socket.socket(); s.settimeout(1)
try: s.connect(("127.0.0.1", int(port))); left = "PROXY-STILL-LISTENING"
except OSError: left = "port-free"
print(o[-300:]); print("rc", p.returncode, left, "ran" if os.path.exists(ran) else "not-run")
EOF
if grep -q "SKIP-NT" "$T/int1.out"; then skip=$((skip+1)); echo "skip: interrupt tests need POSIX process groups (run in the Linux stranger rounds); NOT counted as passed"
else
  grep -qE "^rc (130|1|2|-2) port-free not-run" "$T/int1.out" && none_signed "$T/int1" && ok "interrupt during proxy start-up: command not run, proxy gone, nothing signed" || bad "interrupt at start-up: $(tail -c 300 "$T/int1.out") signed=$(ls "$T/int1")"
  dec "$T/cc/attestation.dsse.json" | "$PY" -I -c 'import json,sys;p=json.loads(sys.stdin.read())["predicate"];sys.exit(0 if p["exit_code"]==130 else 1)' && ok "interrupt during the command: the signed file records exit_code 130 (not a normal run)" || bad "ctrl-c exit_code not 130"
fi

# ---- PowerShell argument fidelity (5.1 and 7): embedded quotes, spaces, empty, metacharacters -------------------------
printf '%s\n' 'for a in "$@"; do printf "[%s]\n" "$a"; done > "$ARGS_OUT"' > "$T/args.sh"
for psx in powershell.exe pwsh; do
  if command -v "$psx" >/dev/null 2>&1 && [ -f "$HERE/stillherd.ps1" ]; then
    PSW="$(cygpath -w "$HERE/stillherd.ps1" 2>/dev/null || echo "$HERE/stillherd.ps1")"; mkdir -p "$T/psq"; : > "$T/args.out"
    ARGS_OUT="$(cygpath -m "$T/args.out" 2>/dev/null || echo "$T/args.out")" SILENT_OUT="$T/psq" SILENT_PORT="$(freeport)" "$psx" -NoProfile -ExecutionPolicy Bypass -File "$PSW" block -- bash "$(cygpath -m "$T/args.sh" 2>/dev/null || echo "$T/args.sh")" 'q"uote' 'a b' '' 'semi;colon' '$HOME' >/dev/null 2>&1
    printf '[q"uote]\n[a b]\n[]\n[semi;colon]\n[$HOME]\n' > "$T/args.want"
    cmp -s "$T/args.out" "$T/args.want" && ok "stillherd.ps1 under $psx: arguments with a double quote, a space, an empty string and metacharacters arrive unchanged" || bad "ps1 args under $psx: $(tr '\n' ' ' < "$T/args.out")"
  else skip=$((skip+1)); echo "skip: no $psx on this machine; NOT counted as passed"; fi
done
kill $S1 $S2 $S3 2>/dev/null

# ---- PowerShell entry point: block, with PowerShell swallowing the first -- -----------------------------------------
if command -v powershell.exe >/dev/null 2>&1 && [ -f "$HERE/stillherd.ps1" ]; then
  PSW="$(cygpath -w "$HERE/stillherd.ps1" 2>/dev/null || echo "$HERE/stillherd.ps1")"; mkdir -p "$T/ps"; printf "exit 4
" > "$T/exit4.sh"
  SILENT_OUT="$T/ps" SILENT_PORT="$(freeport)" powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$PSW" block --allow api.example.com -- bash "$(cygpath -m "$T/exit4.sh" 2>/dev/null || echo "$T/exit4.sh")" >/dev/null 2>&1; prc=$?
  [ $prc -eq 4 ] && [ -f "$T/ps/attestation.dsse.json" ] && ok "stillherd.ps1 block: allowlist options, -- handling and exit code (4) pass through" || bad "ps1 block rc=$prc $(ls "$T/ps")"
  "$PY" -I -c 'import json,base64,sys;p=json.loads(base64.b64decode(json.load(open(sys.argv[1]))["payload"]))["predicate"];sys.exit(0 if "api.example.com" in p["allowlist"] else 1)' "$T/ps/attestation.dsse.json" && ok "stillherd.ps1 block: --allow reached the signed allowlist" || bad "ps1 allowlist"
else skip=$((skip+1)); echo "skip: no powershell.exe (stillherd.ps1 block not run); NOT counted as passed"; fi

echo "$pass passed, $fail failed, $skip skipped"; [ $fail -eq 0 ]
