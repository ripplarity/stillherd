"""mitmproxy addon: block (HTTP 403) every host not on the allowlist; log every attempt as JSONL.

A request is allowed only if EVERY host name the proxy could act on is allowed: the host it will connect to
(the CONNECT target or the request-line host) and the Host header. An allowed Host header on a request to a
refused host, or the reverse, is refused. Matching rules live in allowlist.py (exact host, host:port, *.domain)."""

import json
import os
import sys
import time

from mitmproxy import http

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import allowlist

LOG = os.environ.get("SILENT_LOG", "silent.log.jsonl")
ALLOW = allowlist.parse_list(
    os.environ.get("SILENT_ALLOW", ",".join(allowlist.DEFAULTS))
)


def _write(row):
    row["ts"] = time.time()
    with open(LOG, "a", encoding="utf-8") as f:
        f.write(json.dumps(row, sort_keys=True) + "\n")


def _allowed(host, port=None):
    return allowlist.matches(ALLOW, host, port)


def tls_failed_client(data):
    sni = getattr(data.conn, "sni", None) or "unknown"
    if not _allowed(sni):
        _write(
            {
                "host": sni,
                "path": "",
                "method": "TLS-FAILED",
                "bytes": 0,
                "action": "tls-failed",
                "stage": "tls",
            }
        )


def http_connect(flow: http.HTTPFlow):
    # CONNECT (HTTPS tunnel) to a non-allowlisted host: refuse before any TLS or upstream connection.
    h, p = flow.request.host, flow.request.port
    if not _allowed(h, p):
        _write(
            {
                "host": allowlist.norm_host(h),
                "path": "",
                "method": "CONNECT",
                "bytes": 0,
                "action": "blocked",
                "stage": "connect",
            }
        )
        flow.response = http.Response.make(
            403, b"blocked by stillherd silent", {"Content-Type": "text/plain"}
        )


def request(flow: http.HTTPFlow):
    r = flow.request
    n = len(r.raw_content or b"")
    path = r.path.split("?", 1)[0]  # query strings can hold credentials: never stored
    had_query = "?" in r.path
    target = r.host  # where the proxy will connect
    claimed = r.pretty_host  # Host header, if any
    refused = next((x for x in (target, claimed) if not _allowed(x, r.port)), None)
    row = {
        "host": allowlist.norm_host(refused if refused is not None else target),
        "path": path,
        "had_query": had_query,
        "method": r.method,
        "bytes": n,
        "action": "allowed" if refused is None else "blocked",
        "stage": "request",
    }
    _write(row)
    if refused is not None:
        flow.response = http.Response.make(
            403, b"blocked by stillherd silent", {"Content-Type": "text/plain"}
        )
