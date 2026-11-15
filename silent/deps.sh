#!/usr/bin/env bash
# deps.sh: sourced by silent.sh. Preflight for the tools a run needs, with the exact install line for THIS OS.
# It only PRINTS commands; nothing is installed and sudo is never run.
#   stillherd_os            -> macos | windows | debian | ubuntu | fedora | arch | linux | unknown
#   stillherd_hint TOOL     -> one-line install hint (python3 | mitmdump | cryptography | git)
#   stillherd_preflight     -> prints findings; returns 1 when a REQUIRED tool is missing (python3, mitmdump)
stillherd_os() {
  case "$(uname -s 2>/dev/null)" in
    Darwin) echo macos ;;
    MINGW*|MSYS*|CYGWIN*) echo windows ;;
    Linux)
      ID=""; [ -r /etc/os-release ] && ID="$(. /etc/os-release 2>/dev/null; echo "${ID:-}")"
      case "$ID" in ubuntu|debian|fedora|arch) echo "$ID" ;; *) echo linux ;; esac ;;
    *) echo unknown ;;
  esac
}
stillherd_hint() {
  local os; os="$(stillherd_os)"
  case "$1" in
    python3)
      case "$os" in
        macos) echo "brew install python" ;;
        windows) echo "winget install Python.Python.3.12   (then open a new Git Bash window)" ;;
        ubuntu|debian|wsl) echo "sudo apt install python3" ;;
        fedora) echo "sudo dnf install python3" ;;
        arch) echo "sudo pacman -S python" ;;
        *) echo "install Python 3 from https://www.python.org/downloads/" ;;
      esac ;;
    git)
      case "$os" in
        macos) echo "brew install git" ;;
        windows) echo "winget install Git.Git" ;;
        ubuntu|debian|wsl) echo "sudo apt install git" ;;
        fedora) echo "sudo dnf install git" ;;
        arch) echo "sudo pacman -S git" ;;
        *) echo "install git from https://git-scm.com/downloads" ;;
      esac ;;
    mitmdump)
      case "$os" in
        macos) echo "brew install mitmproxy" ;;
        windows) echo "python -m pip install --user mitmproxy   (or the installer from https://mitmproxy.org/)" ;;
        ubuntu|debian|wsl) echo "sudo apt install python3-venv python3-cryptography && python3 -m venv --system-site-packages ~/.stillherd-venv && ~/.stillherd-venv/bin/pip install mitmproxy && export PATH=\"\$HOME/.stillherd-venv/bin:\$PATH\"" ;;
        fedora) echo "sudo dnf install python3-cryptography && python3 -m venv --system-site-packages ~/.stillherd-venv && ~/.stillherd-venv/bin/pip install mitmproxy && export PATH=\"\$HOME/.stillherd-venv/bin:\$PATH\"" ;;
        arch) echo "sudo pacman -S mitmproxy" ;;
        *) echo "python3 -m venv ~/.stillherd-venv && ~/.stillherd-venv/bin/pip install mitmproxy && export PATH=\"\$HOME/.stillherd-venv/bin:\$PATH\"   (or uv tool install mitmproxy)" ;;
      esac ;;
    cryptography)
      case "$os" in
        ubuntu|debian|wsl) echo "sudo apt install python3-cryptography" ;;
        fedora) echo "sudo dnf install python3-cryptography" ;;
        arch) echo "sudo pacman -S python-cryptography" ;;
        macos) echo "brew install python-cryptography   (or: python3 -m pip install --user cryptography)" ;;
        *) echo "python -m pip install --user cryptography" ;;
      esac ;;
  esac
}
stillherd_preflight() { # $1=quiet|report ; sets SH_PY
  local mode="${1:-quiet}" missing=0
  SH_PY=python3; command -v python3 >/dev/null 2>&1 || SH_PY=python
  if ! command -v "$SH_PY" >/dev/null 2>&1; then
    echo "missing: python3 (required)" >&2; echo "  install: $(stillherd_hint python3)" >&2; missing=1
  elif [ "$mode" = report ]; then echo "ok:      python3 ($("$SH_PY" -c 'import sys;print(".".join(map(str,sys.version_info[:3])))' 2>/dev/null))"; fi
  if ! command -v mitmdump >/dev/null 2>&1; then
    echo "missing: mitmdump (required; the local logging proxy, from the mitmproxy package)" >&2
    echo "  install: $(stillherd_hint mitmdump)" >&2; missing=1
  elif [ "$mode" = report ]; then echo "ok:      mitmdump"; fi
  if command -v "$SH_PY" >/dev/null 2>&1; then
    if ! "$SH_PY" -c 'import cryptography' >/dev/null 2>&1; then
      if [ "${SILENT_MODE-silent}" = observe ]; then
        echo "missing: python 'cryptography' package (optional for watch: without it the table and log are written but no attestation is signed)" >&2
      else
        echo "missing: python 'cryptography' package (required: without it no signed file can be written, so nothing is run)" >&2
        missing=1
      fi
      echo "  install: $(stillherd_hint cryptography)" >&2
    elif [ "$mode" = report ]; then echo "ok:      python cryptography (attestations will be signed)"; fi
  fi
  if [ "$mode" = report ] && ! command -v git >/dev/null 2>&1; then
    echo "note:    git not found (only needed to clone the repo)"; echo "  install: $(stillherd_hint git)"
  fi
  [ $missing -eq 0 ]
}
