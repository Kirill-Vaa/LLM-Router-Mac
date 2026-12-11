#!/usr/bin/env bash
set -euo pipefail
LLM_SRC="$(cd "$(dirname "$0")" && pwd)"
LLM_HOME="$LLM_SRC/run"
LLM_MODELS="$LLM_SRC/models"
OPENCODE_DIR="$HOME/.config/opencode"

echo "→ dependencies"
command -v brew >/dev/null || { echo "Homebrew required: https://brew.sh"; exit 1; }
for package in llama.cpp jq fzf; do brew list "$package" >/dev/null 2>&1 || brew install "$package"; done
brew upgrade llama.cpp >/dev/null 2>&1 || true

echo "→ $LLM_HOME"
mkdir -p "$LLM_HOME/logs" "$LLM_MODELS"
chmod 700 "$LLM_HOME"

if [[ ! -s "$LLM_HOME/api-key" ]]; then
  umask 077
  printf 'sk-local-%s' "$(openssl rand -hex 24)" > "$LLM_HOME/api-key"
  echo "  generated API key"
fi
chmod 600 "$LLM_HOME/api-key"

sed "s|__M__|$LLM_MODELS|g" "$LLM_SRC/models.ini" > "$LLM_HOME/models.ini"

if ! grep -qF "$LLM_SRC/llm.zsh" "$HOME/.zshrc" 2>/dev/null; then
  { echo ""; echo "[[ -f \"$LLM_SRC/llm.zsh\" ]] && source \"$LLM_SRC/llm.zsh\""; } >> "$HOME/.zshrc"
  echo "  added to ~/.zshrc"
fi

if [[ ! -f "$OPENCODE_DIR/opencode.jsonc" && ! -f "$OPENCODE_DIR/opencode.json" ]]; then
  mkdir -p "$OPENCODE_DIR"
  sed "s|~/LLM/run/api-key|$LLM_HOME/api-key|" "$LLM_SRC/opencode.jsonc" > "$OPENCODE_DIR/opencode.jsonc"
  echo "  installed $OPENCODE_DIR/opencode.jsonc"
else
  echo "  opencode config exists in $OPENCODE_DIR — merge the 'local' provider from $LLM_SRC/opencode.jsonc by hand"
fi

cat <<EOF

Done. Next:
  exec zsh                 # reload shell
  llm gpu --persist        # raise GPU memory limit to 19 GB (sudo, survives reboot)
  llm pull core            # ~98 GB: qwen4 + tiel + qwen27-x + inkling + lfm
  llm start && llm use qwen4
  llm doctor
EOF