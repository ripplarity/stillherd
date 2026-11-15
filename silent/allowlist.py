#!/usr/bin/env python3
"""Allowlist entries for silent/block mode: one parser, used by the CLI, silent.sh and the proxy addon.

Entry forms (case-insensitive, trailing dot ignored):
  host                 exact hostname, any port          api.example.com
  host:port            exact hostname and port           api.example.com:443
  *.domain.tld         subdomains only (not the apex, not evilexample.com); at least two labels after the star
  IPv4 / IPv6 literal  exact address, any port, or [v6]:port   127.0.0.1   ::1   [::1]:8080
A bare *, an empty entry, userinfo, paths and spaces are rejected. Nothing is resolved: an IP literal is
never allowed because its name is, and a name is never allowed because its IP is.

CLI:  allowlist.py normalize-list "a,b,c"   -> canonical comma list (exit 2 + message on a bad entry)
      allowlist.py match "a,b,c" HOST [PORT] -> exit 0 if allowed, 1 if not
"""

import ipaddress
import re
import sys

DEFAULTS = ["127.0.0.1", "localhost", "::1"]
_LABEL = re.compile(r"^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$")


def norm_host(h):
    h = (h or "").strip().lower()
    if h.startswith("[") and h.endswith("]"):
        h = h[1:-1]
    h = h.rstrip(".")
    try:
        return str(ipaddress.ip_address(h))
    except ValueError:
        return h


def _valid_name(h):
    return bool(h) and len(h) <= 253 and all(_LABEL.match(x) for x in h.split("."))


def parse_entry(raw):
    """-> (host_or_suffix, wildcard, port or None). Raises ValueError with a readable message."""
    e = (raw or "").strip().lower()
    if not e:
        raise ValueError("empty allowlist entry")
    if e == "*" or e.startswith("*") and not e.startswith("*."):
        raise ValueError(
            f"'{raw.strip()}': a bare * is not allowed; use *.example.com for subdomains"
        )
    if any(c in e for c in " /@?#\\\t"):
        raise ValueError(
            f"'{raw.strip()}': give a hostname or IP, optionally :port (no scheme, path or user@)"
        )
    port = None
    if e.startswith("["):
        m = re.match(r"^\[([0-9a-f:.]+)\](?::(\d{1,5}))?$", e)
        if not m:
            raise ValueError(f"'{raw.strip()}': bad IPv6 form, use [::1] or [::1]:8080")
        host, port = m.group(1), m.group(2)
    elif e.count(":") >= 2:
        host = e  # bare IPv6 literal, no port
    elif ":" in e:
        host, port = e.rsplit(":", 1)
        if not port.isdigit():
            raise ValueError(f"'{raw.strip()}': port must be a number")
    else:
        host = e
    if port is not None:
        p = int(port)
        if not 1 <= p <= 65535:
            raise ValueError(f"'{raw.strip()}': port out of range")
        port = p
    wildcard = host.startswith("*.")
    if wildcard:
        suffix = host[2:].rstrip(".")
        if suffix.count(".") < 1 or not _valid_name(suffix):
            raise ValueError(
                f"'{raw.strip()}': wildcard needs a real domain with at least two labels, e.g. *.example.com"
            )
        try:
            ipaddress.ip_address(suffix)
            raise ValueError(
                f"'{raw.strip()}': wildcard on an IP address is not allowed"
            )
        except ValueError as ex:
            if "wildcard on an IP" in str(ex):
                raise
        return suffix, True, port
    host = norm_host(host)
    try:
        ipaddress.ip_address(host)
    except ValueError:
        if not _valid_name(host):
            raise ValueError(f"'{raw.strip()}': not a valid hostname or IP address")
    return host, False, port


def canonical(entry):
    host, wildcard, port = parse_entry(entry)
    if ":" in host and not wildcard:  # IPv6
        return f"[{host}]:{port}" if port else host
    base = ("*." if wildcard else "") + host
    return f"{base}:{port}" if port else base


def parse_list(csv):
    out = []
    for part in (csv or "").split(","):
        if part.strip():
            c = canonical(part)
            if c not in out:
                out.append(c)
    return out


def matches(entries, host, port=None):
    """entries: canonical strings. host as seen on the request; port int or None."""
    h = norm_host(host)
    for e in entries:
        eh, wild, ep = parse_entry(e)
        if ep is not None and port is not None and int(port) != ep:
            continue
        if ep is not None and port is None:
            continue
        if wild:
            if h.endswith("." + eh) and h != eh:
                return True
        elif h == eh:
            return True
    return False


def read_file(path):
    """--allow-file: one entry per line; # comments, blank lines, CRLF and surrounding spaces are fine."""
    out = []
    with open(path, encoding="utf-8-sig") as f:
        for n, line in enumerate(f, 1):
            line = line.split("#", 1)[0].strip()
            if line:
                try:
                    out.append(canonical(line))
                except ValueError as ex:
                    raise ValueError(f"{path} line {n}: {ex}")
    return out


if __name__ == "__main__":
    a = sys.argv[1:]
    try:
        if len(a) == 2 and a[0] == "normalize-list":
            print(",".join(parse_list(a[1])))
        elif len(a) == 2 and a[0] == "read-file":
            print(",".join(read_file(a[1])))
        elif len(a) in (3, 4) and a[0] == "match":
            sys.exit(
                0
                if matches(parse_list(a[1]), a[2], int(a[3]) if len(a) == 4 else None)
                else 1
            )
        else:
            sys.exit("usage: allowlist.py normalize-list CSV | match CSV HOST [PORT]")
    except ValueError as ex:
        print(f"allowlist: {ex}", file=sys.stderr)
        sys.exit(2)
