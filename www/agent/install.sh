#!/usr/bin/env bash
# ShadowCypher Guardian Agent — one-liner installer
# Usage: curl -fsSL https://shadowcypher.site/agent/install.sh | bash
set -euo pipefail

CYAN='\033[38;2;0;224;164m'
BOLD='\033[1m'
DIM='\033[2m'
RESET='\033[0m'

INSTALL_DIR="$HOME/.local/share/shadowcypher-agent"
BIN_DIR="$HOME/.local/bin"
PATH_ORIG="$PATH"
GITHUB_REPO="jakes1345/ShadowCypher"
GITHUB_API="https://api.github.com"
# Used when there is no agent-v* release on GitHub: the agent as it is on main.
AGENT_FALLBACK_URL="https://raw.githubusercontent.com/$GITHUB_REPO/main/agent/shadowcypher_agent.py"

die() {
    echo "[!] $*" >&2
    echo "[!] Guardian Agent was NOT installed." >&2
    exit 1
}

echo -e "\n${CYAN}${BOLD}ShadowCypher Guardian Agent${RESET}"
echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}\n"

command -v curl &>/dev/null || die "curl not found"

# ── 1. Python check ──────────────────────────────────────────────────────────
if ! command -v python3 &>/dev/null; then
    echo "[!] python3 not found"
    if command -v apt-get &>/dev/null; then
        echo "[*] installing python3..."
        sudo apt-get install -y python3 python3-venv || die "could not install python3"
    elif command -v pacman &>/dev/null; then
        sudo pacman -S --noconfirm python || die "could not install python"
    elif command -v dnf &>/dev/null; then
        sudo dnf install -y python3 || die "could not install python3"
    else
        die "install Python 3.9+ and re-run"
    fi
fi

PY="$(command -v python3)"
PY_VER="$("$PY" -c 'import sys; print(sys.version_info[:2] >= (3,9))')"
if [ "$PY_VER" != "True" ]; then
    die "Python 3.9+ required (found $("$PY" --version))"
fi
echo "  Python:   $("$PY" --version)"

# Debian and Ubuntu ship venv separately.
if ! "$PY" -c 'import venv, ensurepip' &>/dev/null; then
    if command -v apt-get &>/dev/null; then
        echo "[*] installing python3-venv..."
        sudo apt-get install -y python3-venv || die "could not install python3-venv"
    else
        die "Python's venv module is missing; install it and re-run"
    fi
fi

# ── 2. Download agent ────────────────────────────────────────────────────────
mkdir -p "$INSTALL_DIR" "$BIN_DIR"

# Try GitHub releases first (agent-v* tags); fall back to the agent on main.
AGENT_URL=""
echo "[*] Looking up latest release..."
RELEASE_JSON="$(curl -fsSL --max-time 10 \
    -H "Accept: application/vnd.github+json" \
    "$GITHUB_API/repos/$GITHUB_REPO/releases" 2>/dev/null || true)"
if [[ -n "$RELEASE_JSON" ]]; then
    AGENT_URL="$(echo "$RELEASE_JSON" | "$PY" -c "
import sys, json
releases = json.load(sys.stdin)
for r in releases:
    if r.get('tag_name','').startswith('agent-v') and not r.get('prerelease') and not r.get('draft'):
        for a in r.get('assets', []):
            if a['name'] == 'shadowcypher_agent.py':
                print(a['browser_download_url'])
                sys.exit(0)
" 2>/dev/null || true)"
fi

if [[ -z "$AGENT_URL" ]]; then
    echo "[*] No agent release on GitHub — using the latest agent from the repository"
    AGENT_URL="$AGENT_FALLBACK_URL"
else
    echo "[*] Found release asset: $AGENT_URL"
fi

echo "[*] Downloading agent to $INSTALL_DIR..."
TMP_AGENT="$(mktemp)"
trap 'rm -f "$TMP_AGENT"' EXIT
curl -fsSL --max-time 60 "$AGENT_URL" -o "$TMP_AGENT" \
    || die "download failed: $AGENT_URL"
# Make sure we got the agent, not an error page.
if ! head -n 1 "$TMP_AGENT" | grep -q '^#!/usr/bin/env python3' \
    || ! "$PY" -m py_compile "$TMP_AGENT" 2>/dev/null; then
    die "downloaded file is not the Guardian agent: $AGENT_URL"
fi
mv "$TMP_AGENT" "$INSTALL_DIR/shadowcypher_agent.py"
chmod +x "$INSTALL_DIR/shadowcypher_agent.py"

# ── 3. Create venv and install deps ─────────────────────────────────────────
echo "[*] Setting up Python environment..."
"$PY" -m venv "$INSTALL_DIR/.venv" || die "could not create the Python environment"
"$INSTALL_DIR/.venv/bin/pip" install --quiet --upgrade pip || die "pip upgrade failed"
"$INSTALL_DIR/.venv/bin/pip" install --quiet requests || die "could not install requests"

# ── 4. Write wrapper script ──────────────────────────────────────────────────
cat > "$INSTALL_DIR/shadow-agent" <<WRAPPER
#!/usr/bin/env bash
exec "$INSTALL_DIR/.venv/bin/python" "$INSTALL_DIR/shadowcypher_agent.py" "\$@"
WRAPPER
chmod +x "$INSTALL_DIR/shadow-agent"

# Symlink to ~/.local/bin so it's in PATH
ln -sf "$INSTALL_DIR/shadow-agent" "$BIN_DIR/shadow-agent"

# Ensure ~/.local/bin is in PATH for this session
export PATH="$BIN_DIR:$PATH"

# The agent must at least start before we call it installed.
"$INSTALL_DIR/shadow-agent" --help &>/dev/null || die "the agent does not start"

# ── 5. Configure ─────────────────────────────────────────────────────────────
# When this script is piped into bash, stdin is the script itself, so the
# agent's prompts read from the terminal instead.
CONFIGURED=0
echo ""
echo -e "${CYAN}${BOLD}Configuration${RESET}"
echo -e "${DIM}Get your API key at: https://shadowcypher.site → Account → API Key${RESET}"
echo ""
if [ -r /dev/tty ] && { true </dev/tty; } 2>/dev/null; then
    if "$INSTALL_DIR/shadow-agent" init </dev/tty; then
        CONFIGURED=1
    else
        echo "[!] Setup didn't finish. Run 'shadow-agent init' to try again."
    fi
else
    echo "[*] No terminal to ask for your API key. Run 'shadow-agent init' to set it."
fi

# ── 6. Install systemd service (if available) ────────────────────────────────
echo ""
SERVICE=0
if [ "$CONFIGURED" = 1 ] && command -v systemctl &>/dev/null && systemctl --user status &>/dev/null; then
    echo "[*] Installing Guardian as a persistent service..."
    if "$INSTALL_DIR/shadow-agent" install-service; then
        SERVICE=1
    else
        echo "[!] Couldn't install the service. Run 'shadow-agent run' to start it by hand."
    fi
elif [ "$CONFIGURED" = 1 ]; then
    echo "[*] systemd not available — run manually:"
    echo "    shadow-agent run"
fi

# ── 7. Done ──────────────────────────────────────────────────────────────────
echo ""
echo -e "${CYAN}${BOLD}✓ Guardian Agent installed${RESET} ${DIM}($INSTALL_DIR)${RESET}"
if [ "$CONFIGURED" != 1 ]; then
    echo "  Not configured yet: run 'shadow-agent init', then 'shadow-agent install-service'."
elif [ "$SERVICE" != 1 ]; then
    echo "  Not running as a service: start it with 'shadow-agent run'."
fi
echo ""
echo "  Commands:"
echo "    shadow-agent status            # check daemon status"
echo "    shadow-agent update            # check for and apply updates"
echo "    shadow-agent once              # run a single scan"
echo "    shadow-agent uninstall-service # remove daemon"
echo ""
case ":$PATH_ORIG:" in
    *":$BIN_DIR:"*) ;;
    *)
        echo -e "${DIM}Add $BIN_DIR to your PATH if not already there:${RESET}"
        echo "    echo 'export PATH=\"\$HOME/.local/bin:\$PATH\"' >> ~/.bashrc"
        echo ""
        ;;
esac
