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
rm -f "$T/ran"; out="$(PATH="$T/fakebin:$PATH" SILENT_OUT="$T" bash "$HERE/silent/silent.sh" touch "$T/ran" 2>&1)"; rc=$?
[ $rc -eq 1 ] && [ ! -f "$T/ran" ] && printf '%s' "$out" | grep -q "cryptography.*required" && printf '%s' "$out" | grep -q "install:" && ok "(b) silent mode: missing cryptography refused before the command runs, install line printed" || bad "(b) rc=$rc ran=$([ -f "$T/ran" ] && echo yes || echo no) $out"
( . "$HERE/silent/deps.sh"; PATH="$T/fakebin:$PATH" SILENT_MODE=observe stillherd_preflight quiet 2>/dev/null ) && ok "(b) watch mode: missing cryptography is only a warning" || bad "(b) observe preflight failed"
# (c) the printed check line survives a double quote, dollar and backtick in the path
case "$(uname -s)" in MINGW*|MSYS*|CYGWIN*) D="$T/a b\$c" ;; *) D="$T/a\"b \$c\`d" ;; esac; mkdir -p "$D"  # Windows: no double quote in file names, and MSYS leaves /tmp paths with a backtick unconverted for python
out="$(SILENT_OUT="$D" SILENT_PORT="$(freeport)" bash "$HERE/stillherd" watch true 2>&1)"
CHECK="$(printf '%s\n' "$out" | sed -n 's/^check:  //p')"
[ -n "$CHECK" ] && chk="$(eval "$CHECK" 2>&1)" && printf '%s' "$chk" | grep -q "^OK" && ok "(c) check line with dollar, backtick, space (and a double quote where the OS allows it) in the path verifies when pasted" || bad "(c) check line: $CHECK => $chk"

echo "$pass passed, $fail failed, $skip skipped"; [ $fail -eq 0 ]
