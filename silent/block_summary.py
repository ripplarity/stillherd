#!/usr/bin/env python3
"""block_summary.py LOG.jsonl EXIT_CODE ALLOW_CSV: end-of-run summary for silent/block mode, 80 columns.
Allowed hosts with request counts, refused hosts with attempt counts, request bytes sent to non-local hosts."""

import collections
import json
import os
import sys

sys.path.insert(
    0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "egress")
)
from rules import is_local

W = 80


def short(h, room):
    return h if len(h) <= room else h[: room - 3] + "..."


def render(rows, rc, allow):
    if not rows:
        return (
            "no traffic reached the proxy: the command may ignore proxy settings\n"
            "(clients that ignore HTTP_PROXY / HTTPS_PROXY, e.g. some Go, Java and\n"
            "Node programs, are not seen by this tool; this is NOT 'nothing was sent')"
        )
    ok = collections.Counter()
    no = collections.Counter()
    ext = 0
    for r in rows:
        h = r["host"]
        if r.get("action") == "allowed":
            ok[h] += 1
            if not is_local(h):
                ext += int(r.get("bytes", 0))
        else:
            no[h] += 1
    out = []
    out.append("allowed hosts (requests):")
    for h, n in sorted(ok.items(), key=lambda x: (-x[1], x[0])):
        out.append(f"  {short(h, W - 12):<{W - 12}} {n:>6}")
    if not ok:
        out.append("  (none)")
    out.append("refused hosts (attempts):")
    for h, n in sorted(no.items(), key=lambda x: (-x[1], x[0])):
        out.append(f"  {short(h, W - 12):<{W - 12}} {n:>6}")
    if not no:
        out.append("  (none)")
    out.append(f"request bytes sent to non-local hosts: {ext}")
    if rc != 0 and no:
        out.append(
            "refused hosts may be why the command failed; to allow one: --allow HOST"
        )
    return "\n".join(out)


if __name__ == "__main__":
    log, rc, allow = (
        sys.argv[1],
        int(sys.argv[2]),
        sys.argv[3] if len(sys.argv) > 3 else "",
    )
    rows = (
        [json.loads(l) for l in open(log, encoding="utf-8") if l.strip()]
        if os.path.exists(log)
        else []
    )
    print(render(rows, rc, allow))
