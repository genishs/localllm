#!/usr/bin/env bash
# install.sh - localllm client installer for Linux
# Installs the opencode coding agent and connects it to a llama.cpp router server (Strix Halo LLM server).
#
#   One line:
#     curl -fsSL https://raw.githubusercontent.com/genishs/localllm/main/client/linux/install.sh | bash
#   Or save and run:
#     bash install.sh
#
# Steps (safe to re-run):
#   1 Server address   2 API key + connection test   3 opencode v1.18.35 (pinned, sha256-verified)
#   4 opencode config (auto-update off)   5 Work folder + launcher   6 Usage summary / start
#
# Auto-update is disabled on purpose: opencode is installed from official release tarballs,
# so the pinned version verified against the server is kept without breaking changes.
#
# License: MIT (opencode by anomalyco). This script downloads official binaries and verifies sha256.

set -euo pipefail

VER="v1.18.35"
DEFAULT_PORT=8080
DEFAULT_CONTEXT=65536

# SHA256 checksums for official release tarballs
SHA_X64="c8f888b451f5494a18f858fffb0e0b68f4e4baa9c241761c5f206884f0fa640d"
SHA_X64_BASELINE="90c97d4a24d36437bce36f27195c9cd2e0b70ed037a04d1c6a6740eb246c2a73"
SHA_ARM64="f7f2ba59ee8aa94d388f9696575a32d20e71c2ee48def9f80fc693a60fec6c72"

# Terminal formatting
GREEN="\033[0;32m"
RED="\033[0;31m"
YELLOW="\033[1;33m"
CYAN="\033[0;36m"
BOLD="\033[1m"
NC="\033[0m"

ok()   { echo -e "   ${GREEN}OK${NC}  $*"; }
bad()  { echo -e "   ${RED}XX${NC}  $*"; }
info() { echo -e "       ${YELLOW}$*${NC}"; }
step() { echo ""; echo -e "${CYAN}${BOLD}== $*${NC}"; }

# Safe user input reader (handles piped execution: curl ... | bash)
read_input() {
  local prompt="$1"
  local var_name="$2"
  local val=""
  if [ -t 0 ]; then
    read -r -p "$prompt" val
  elif [ -e /dev/tty ]; then
    read -r -p "$prompt" val </dev/tty
  else
    read -r val
  fi
  eval "$var_name=\"\$val\""
}

read_secret() {
  local prompt="$1"
  local var_name="$2"
  local val=""
  if [ -t 0 ]; then
    read -r -s -p "$prompt" val
    echo ""
  elif [ -e /dev/tty ]; then
    read -r -s -p "$prompt" val </dev/tty
    echo ""
  else
    read -r val
  fi
  eval "$var_name=\"\$val\""
}

ask_yesno() {
  local q="$1"
  local def="$2"
  local hint="y/N"
  [ "$def" = "y" ] && hint="Y/n"
  local ans=""
  read_input "$q ($hint) " ans
  ans="$(echo "$ans" | tr '[:upper:]' '[:lower:]' | xargs)"
  if [ -z "$ans" ]; then
    [ "$def" = "y" ] && return 0 || return 1
  fi
  case "$ans" in
    y|yes) return 0 ;;
    *) return 1 ;;
  esac
}

# Normalize input into http://host:port URL
convert_to_server_url() {
  local raw="$1"
  raw="$(echo "$raw" | sed -e 's|^[[:space:]]*||' -e 's|[[:space:]]*$||' -e 's|/v1$||' -e 's|/$||')"
  if [ -z "$raw" ]; then echo ""; return; fi

  if [[ ! "$raw" =~ ^[A-Za-z][A-Za-z0-9+.-]*:// ]]; then
    if [[ "$raw" =~ :[0-9]+$ ]]; then
      raw="http://$raw"
    else
      raw="http://${raw}:${DEFAULT_PORT}"
    fi
  fi
  echo "$raw"
}

# Save environment variable to user's profile (.bashrc and .profile)
persist_env() {
  local key="$1"
  local val="$2"
  export "$key=$val"

  for rc in "$HOME/.bashrc" "$HOME/.profile"; do
    if [ -f "$rc" ]; then
      sed -i "/export ${key}=/d" "$rc"
      echo "export ${key}=\"${val}\"" >> "$rc"
    fi
  done
  if [ -f "$HOME/.zshrc" ]; then
    sed -i "/export ${key}=/d" "$HOME/.zshrc"
    echo "export ${key}=\"${val}\"" >> "$HOME/.zshrc"
  fi
}

# Detect local IP routed toward target server
get_local_ip() {
  local host="$1"
  local ip=""
  if command -v ip >/dev/null 2>&1; then
    ip=$(ip route get "$host" 2>/dev/null | awk '{print $7; exit}' || true)
  fi
  if [ -z "$ip" ] && command -v hostname >/dev/null 2>&1; then
    ip=$(hostname -I 2>/dev/null | awk '{print $1}' || true)
  fi
  echo "$ip"
}

# ---------------------------------------------------------------- 1/6 Server address
step "1/6 Server address"
info "Enter the address (IP) of your Strix Halo LLM server."
info "On the server run  ~/llm-router.sh status  (or  hostname -I )  to see it, e.g. 192.168.0.10"

SAVED_URL="${LLM_URL:-}"
if [ -z "$SAVED_URL" ] && [ -f "$HOME/.bashrc" ]; then
  SAVED_URL=$(grep -E '^export LLM_URL=' "$HOME/.bashrc" 2>/dev/null | tail -1 | cut -d'"' -f2 || true)
fi

URL=""
while [ -z "$URL" ]; do
  prompt="   Server address"
  [ -n "$SAVED_URL" ] && prompt="   Server address [$SAVED_URL]"
  read_input "$prompt: " answer
  answer="$(echo "$answer" | xargs)"
  if [ -z "$answer" ]; then
    if [ -n "$SAVED_URL" ]; then
      URL="$SAVED_URL"
    else
      bad "The server address is required."
    fi
  else
    URL="$(convert_to_server_url "$answer")"
    if [ -z "$URL" ]; then
      bad "Not a valid address: $answer (examples: 192.168.0.10, 192.168.0.10:8080, http://192.168.0.10:8080)"
    fi
  fi
done

persist_env "LLM_URL" "$URL"
ok "server = $URL  (saved in LLM_URL)"

# ---------------------------------------------------------------- 2/6 API key + connection test
step "2/6 API key and connection test"
SERVER_HOST="$(echo "$URL" | awk -F[/:] '{print $4}')"
SERVER_PORT="$(echo "$URL" | awk -F[/:] '{print $5}')"
[ -z "$SERVER_PORT" ] && SERVER_PORT=80

# TCP ping check
TCP_OK=0
if timeout 3 bash -c "</dev/tcp/${SERVER_HOST}/${SERVER_PORT}" 2>/dev/null; then
  TCP_OK=1
elif command -v nc >/dev/null 2>&1 && nc -z -w 3 "$SERVER_HOST" "$SERVER_PORT" 2>/dev/null; then
  TCP_OK=1
fi

if [ "$TCP_OK" -eq 0 ]; then
  LOCAL_IP="$(get_local_ip "$SERVER_HOST")"
  [ -z "$LOCAL_IP" ] && LOCAL_IP="<this machine IP>"
  bad "Cannot connect to $URL from this machine (port $SERVER_PORT is not reachable)."
  info "This machine's address: $LOCAL_IP"
  info "If the server firewall is blocking it, run this ON THE SERVER:"
  info "    ~/llm-allow.sh $LOCAL_IP"
  info "Also check: the server is on (~/llm-router.sh status) and on the same network."
  info "Then run this installer again."
  exit 1
fi

KEY="${LLM_KEY:-}"
if [ -z "$KEY" ] && [ -f "$HOME/.bashrc" ]; then
  KEY=$(grep -E '^export LLM_KEY=' "$HOME/.bashrc" 2>/dev/null | tail -1 | cut -d'"' -f2 || true)
fi

if [ -n "$KEY" ]; then
  if ! ask_yesno "   A saved API key was found. Keep it?" "y"; then
    KEY=""
  fi
fi

MODEL_IDS=""
for attempt in 1 2 3; do
  if [ -z "$KEY" ]; then
    read_secret "   API key (typing is hidden): " KEY
    KEY="$(echo "$KEY" | xargs)"
    if [ -z "$KEY" ]; then
      bad "Empty key (try $attempt of 3)"
      continue
    fi
  fi

  HTTP_CODE=$(curl -s -m 15 -o /tmp/localllm-models.json -w "%{http_code}" -H "Authorization: Bearer $KEY" "$URL/v1/models" || echo "000")
  if [ "$HTTP_CODE" = "200" ]; then
    persist_env "LLM_KEY" "$KEY"
    MODEL_IDS=$(python3 -c "import json; print(' '.join(m['id'] for m in json.load(open('/tmp/localllm-models.json'))['data']))" 2>/dev/null || true)
    break
  elif [ "$HTTP_CODE" = "401" ] || [ "$HTTP_CODE" = "403" ]; then
    bad "The server rejected the API key (HTTP $HTTP_CODE, try $attempt of 3)."
    KEY=""
  else
    bad "Server returned HTTP $HTTP_CODE. Is $URL the llama.cpp router server?"
    exit 1
  fi
done

if [ -z "$MODEL_IDS" ]; then
  bad "No valid API key after 3 attempts. Obtain the key from the server owner and retry."
  exit 1
fi
ok "server reachable, API key accepted. models: $MODEL_IDS"

# ---------------------------------------------------------------- 3/6 opencode installation
step "3/6 opencode $VER"

ARCH="$(uname -m)"
TARBALL=""
EXPECTED_SHA=""

case "$ARCH" in
  x86_64)
    TARBALL="opencode-linux-x64.tar.gz"
    EXPECTED_SHA="$SHA_X64"
    ;;
  aarch64|arm64)
    TARBALL="opencode-linux-arm64.tar.gz"
    EXPECTED_SHA="$SHA_ARM64"
    ;;
  *)
    bad "Unsupported CPU architecture: $ARCH"
    exit 1
    ;;
esac

INSTALL_DIR="$HOME/.local/share/opencode"
BIN_DIR="$HOME/.local/bin"
mkdir -p "$INSTALL_DIR" "$BIN_DIR"

CURRENT_VER=""
if [ -x "$BIN_DIR/opencode" ]; then
  CURRENT_VER="$("$BIN_DIR/opencode" --version 2>/dev/null | head -1 | xargs || true)"
fi

WANT_VER="${VER#v}"
if [ "$CURRENT_VER" = "$WANT_VER" ]; then
  ok "already installed: opencode $CURRENT_VER ($BIN_DIR/opencode)"
else
  info "Downloading opencode $VER ($TARBALL)..."
  TMP_DIR="$(mktemp -d /tmp/opencode-setup.XXXXXX)"
  trap 'rm -rf "$TMP_DIR"' EXIT

  DOWNLOAD_URL="https://github.com/anomalyco/opencode/releases/download/$VER/$TARBALL"
  curl -fsSL -o "$TMP_DIR/$TARBALL" "$DOWNLOAD_URL"

  GOT_SHA="$(sha256sum "$TMP_DIR/$TARBALL" | awk '{print $1}')"
  if [ "$GOT_SHA" != "$EXPECTED_SHA" ]; then
    bad "SHA256 checksum mismatch for $TARBALL! Download corrupted or tampered."
    exit 1
  fi
  ok "sha256 verified ($GOT_SHA)"

  rm -rf "$INSTALL_DIR"/*
  tar -xzf "$TMP_DIR/$TARBALL" -C "$INSTALL_DIR"
  chmod +x "$INSTALL_DIR/opencode" 2>/dev/null || true
  ln -sf "$INSTALL_DIR/opencode" "$BIN_DIR/opencode"

  # Verify baseline fallback for x86_64 if initial binary fails to run
  if ! "$BIN_DIR/opencode" --version >/dev/null 2>&1 && [ "$ARCH" = "x86_64" ]; then
    info "Standard build failed to execute, trying baseline build..."
    TARBALL="opencode-linux-x64-baseline.tar.gz"
    EXPECTED_SHA="$SHA_X64_BASELINE"
    curl -fsSL -o "$TMP_DIR/$TARBALL" "https://github.com/anomalyco/opencode/releases/download/$VER/$TARBALL"
    GOT_SHA="$(sha256sum "$TMP_DIR/$TARBALL" | awk '{print $1}')"
    if [ "$GOT_SHA" != "$EXPECTED_SHA" ]; then
      bad "SHA256 mismatch for baseline tarball."
      exit 1
    fi
    tar -xzf "$TMP_DIR/$TARBALL" -C "$INSTALL_DIR"
    chmod +x "$INSTALL_DIR/opencode"
  fi

  ok "opencode $("$BIN_DIR/opencode" --version 2>/dev/null || echo "$WANT_VER") installed to $BIN_DIR/opencode"
fi

# Ensure ~/.local/bin is in PATH
if [[ ":$PATH:" != *":$BIN_DIR:"* ]]; then
  export PATH="$BIN_DIR:$PATH"
  for rc in "$HOME/.bashrc" "$HOME/.profile"; do
    if [ -f "$rc" ] && ! grep -q '\.local/bin' "$rc"; then
      echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$rc"
    fi
  done
  [ -f "$HOME/.zshrc" ] && ! grep -q '\.local/bin' "$HOME/.zshrc" && echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$HOME/.zshrc"
  ok "added $BIN_DIR to PATH in shell profile"
fi

# ---------------------------------------------------------------- 4/6 opencode config
step "4/6 opencode config"
CONFIG_FILE="$HOME/.config/opencode/opencode.json"
mkdir -p "$(dirname "$CONFIG_FILE")"

python3 - <<EOF
import json, os, datetime

config_path = os.path.expanduser("$CONFIG_FILE")
server_url = "$URL"
model_ids = "$MODEL_IDS".split()

# Model metadata table (35 models)
known = {
    "cn":   {"name": "Qwen3-Coder-Next 80B-A3B | Q4_K_M"},
    "q36":  {"name": "Qwen3.6-35B-A3B | UD-Q6_K + MTP"},
    "mg":   {"name": "Muse Glimmer 30B | Q4_K_XL + DFlash"},
    "orn":  {"name": "Ornith-1.5-35B-A3B | Q6_K + MTP"},
    "fn":   {"name": "Qwen3.8-Flash-Next Coder (pruned) | IQ1_M"},
    "mel":  {"name": "Mellum2.1-12B-A2.5B Thinking | Q8_0"},
    "bolt": {"name": "Nemotron 3.5 Bolt 74B-A9B | 2-bit QAT + DFlash"},
    "lfm":  {"name": "LFM2.5-24B-A2B | Q8_0"},
    "mcv":  {"name": "MiniCPM-V 4.7 35B-A3B | Q6_K + DSpark"},
    "q38":  {"name": "Qwen3.8-27B (dense) | UD-Q6_K + MTP"},
    "aw":   {"name": "Qwen-AgentWorld 35B-A3B | UD-Q6_K [world model]"},
    "ff":   {"name": "Qwen3.8-Flash-Next (full) | IQ3_XXS"},
    "c7":   {"name": "Qwen2.5-Coder-7B | Q8_0 [32K context]", "context": 32768},
    "c7r":  {"name": "Qwen2.5-Coder-7B + React LoRA | Q8_0 [32K context]", "context": 32768},
    "c1":   {"name": "Qwen2.5-Coder-1.5B | F16 [32K context]", "context": 32768},
    "ex45": {"name": "EXAONE-4.5-33B | Q4_K_M + Vision"},
    "tiel": {"name": "Cyber-Tiel-Coder-35B-A3B | UD-Q4_K_M + MTP", "context": 262144},
    "nsv":  {"name": "NVIDIA Nemotron 3.5 Super-VL 120B-A12B | UD-IQ3_XXS [needs 59GiB GTT]"},
    "rip":  {"name": "Ripple-65B Preview (dense) | AD-Q4_K_M [needs llama.cpp b12604]"},
    "ms4":  {"name": "Mistral Small 4 119B | UD-IQ3_S + Vision"},
    "rip5": {"name": "Ripple-65B Preview (dense) | AD-Q5_K_M [needs llama.cpp b12604]"},
    "glm":  {"name": "GLM-5.3-Flash Coder RCO-152E 170B-A17B | IQ2_XXS-downIQ2_S"},
    "raon": {"name": "KRAFTON Raon-1 mini 28.8B-A4.3B | Q8_0"},
    "flint": {"name": "Recursive Flint 1.1 39.8B-A2.5B | Q8_0"},
    "hcx":  {"name": "NAVER HyperCLOVA X SEED Think 32B | Q4_K_M + Vision"},
    "solar": {"name": "Upstage Solar Open 2 250B-A15B | IQ1_M [experimental, 8K context]", "context": 8192},
    "orn122": {"name": "Ornith-1.5-122B | UD-IQ3_XXS"},
    "ling": {"name": "inclusionAI Ling-3.0-flash 124B-A5.1B | AD-IQ2_M"},
    "ink": {"name": "Thinking Machines Inkling 2 Mini 26B | UD-Q8_K_XL + Vision"},
    "g31": {"name": "Google Gemma 4 31B | Q8_0 + Vision + MTP"},
    "g26": {"name": "Google Gemma 4 26B-A4B | QAT q4_0 + Vision"},
    "nlt": {"name": "NVIDIA Nemotron 3.5 Lightning 30B-A3B | Q8_0 + MTP"},
    "gran": {"name": "IBM Granite 4.2 30B | Q8_0"},
    "sage": {"name": "InternScience Sage-A1.5 36B | Q8_0"},
    "dsv": {"name": "DeepSeek-V4.1-Flash-1017 763B | GSQ-RCO IQ1_M [experimental, run dsv-run.sh]", "context": 16384}
}

old = {}
if os.path.exists(config_path):
    try:
        with open(config_path, "r", encoding="utf-8") as f:
            old = json.load(f)
        bak = f"{config_path}.bak-{datetime.datetime.now().strftime('%Y%m%d-%H%M%S')}"
        with open(bak, "w", encoding="utf-8") as f:
            json.dump(old, f, indent=2)
    except Exception:
        pass

models = {}
for mid in model_ids:
    meta = known.get(mid, {})
    name = meta.get("name", mid)
    ctx = meta.get("context", 65536)
    m = {
        "name": name,
        "limit": {"context": ctx, "output": 16384}
    }
    if mid == "mg":
        m["options"] = {"chat_template_kwargs": {"reasoning_strength": "low"}}
        m["variants"] = {
            "low": {"chat_template_kwargs": {"reasoning_strength": "low"}},
            "xhigh": {"chat_template_kwargs": {"reasoning_strength": "xhigh"}}
        }
    elif mid == "bolt":
        m["options"] = {"chat_template_kwargs": {"enable_thinking": False}}
        m["variants"] = {
            "fast": {"chat_template_kwargs": {"enable_thinking": False}},
            "think": {"chat_template_kwargs": {"enable_thinking": True}}
        }
    models[mid] = m

halo = {
    "npm": "@ai-sdk/openai-compatible",
    "name": "Strix Halo LLM",
    "options": {"baseURL": f"{server_url}/v1", "apiKey": "{env:LLM_KEY}"},
    "models": models
}

providers = old.get("provider", {})
providers["halo"] = halo

default_model = "halo/cn" if "cn" in model_ids else f"halo/{model_ids[0]}"
cur_model = old.get("model", "")
if cur_model.startswith("halo/") and cur_model[5:] in model_ids:
    default_model = cur_model

conf = old.copy()
conf["\$schema"] = "https://opencode.ai/config.json"
conf["enabled_providers"] = ["halo"]
conf["provider"] = providers
conf["model"] = default_model
conf["share"] = "disabled"
conf["autoupdate"] = False
if "permission" not in conf:
    conf["permission"] = {"edit": "ask", "bash": "ask"}

with open(config_path, "w", encoding="utf-8") as f:
    json.dump(conf, f, indent=2, ensure_ascii=False)
    f.write("\n")
EOF

persist_env "OPENCODE_CONFIG" "$CONFIG_FILE"
persist_env "OPENCODE_DISABLE_AUTOUPDATE" "true"
ok "wrote $CONFIG_FILE (provider halo, $(echo "$MODEL_IDS" | wc -w) models, auto-update off)"

# ---------------------------------------------------------------- 5/6 Work folder + launcher
step "5/6 Work folder and launcher"
DEFAULT_WORK="$HOME/workspace/study"
[ -d "$HOME/Documents/workspace/study" ] && DEFAULT_WORK="$HOME/Documents/workspace/study"

read_input "   Work folder (opencode starts here) [$DEFAULT_WORK]: " WORK
WORK="$(echo "$WORK" | xargs)"
[ -z "$WORK" ] && WORK="$DEFAULT_WORK"
mkdir -p "$WORK"
ok "$WORK"

# Create helper launcher in ~/.local/bin/opencode-local
LAUNCHER="$BIN_DIR/opencode-local"
cat <<LAUNCHER_EOF > "$LAUNCHER"
#!/usr/bin/env bash
cd "$WORK" && exec "$BIN_DIR/opencode" "\$@"
LAUNCHER_EOF
chmod +x "$LAUNCHER"
ok "launcher created: $LAUNCHER"

# Optional desktop file if ~/Desktop exists
if [ -d "$HOME/Desktop" ]; then
  cat <<DESKTOP_EOF > "$HOME/Desktop/opencode-local.desktop"
[Desktop Entry]
Type=Application
Name=OpenCode Local LLM
Exec=bash -c '$LAUNCHER'
Icon=utilities-terminal
Terminal=true
Categories=Development;
DESKTOP_EOF
  chmod +x "$HOME/Desktop/opencode-local.desktop" 2>/dev/null || true
  ok "desktop shortcut: $HOME/Desktop/opencode-local.desktop"
fi

# ---------------------------------------------------------------- 6/6 Done
step "6/6 Done"
PICK="cn"
[[ "$MODEL_IDS" =~ "q36" ]] && PICK="q36"
[[ "$MODEL_IDS" =~ "tiel" ]] && PICK="tiel"

echo -e "   ${BOLD}models${NC}  : $(for m in $MODEL_IDS; do echo -n "halo/$m  "; done)"
echo -e "   ${BOLD}start${NC}   : opencode-local -m halo/$PICK       (or: opencode --auto -m halo/$PICK)"
echo -e "   ${BOLD}switch${NC}  : in a session, type /models to switch models dynamically"
echo -e "   ${BOLD}server${NC}  : $URL (API key saved in LLM_KEY)"
echo -e "   ${BOLD}updates${NC} : auto-update disabled (pinned $VER)"
echo ""

if ask_yesno "Start opencode now?" "y"; then
  cd "$WORK"
  exec "$BIN_DIR/opencode" -m "halo/$PICK"
fi
