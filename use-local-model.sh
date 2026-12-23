#!/bin/bash
# Switch Claude Code (VS Code extension and CLI) to the local Qwen4 model for ONE folder, or back.
#   ./use-local-model.sh on  [folder]    default folder: ~/qwen4-local-workspace
#   ./use-local-model.sh off [folder]
#   ./use-local-model.sh status [folder]
# It edits <folder>/.claude/settings.local.json (a per-user file Claude Code never commits); other
# folders, other VS Code windows and already-running Claude Code sessions are unaffected.
# Takes effect for NEW Claude Code sessions opened in that folder; the backend is ./server-claude.sh.
# The API key is NOT copied into the folder: Claude Code runs tools/print-api-key.sh (apiKeyHelper),
# which reads the owner-only ./server-api-key file.
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
ACTION="${1:-}"
DIR="${2:-$HOME/qwen4-local-workspace}"
case "$ACTION" in on|off|status) ;; *) sed -n 2,5p "$0"; exit 1 ;; esac
[ "$ACTION" = on ] && mkdir -p "$DIR"
[ -d "$DIR" ] || { echo "no such folder: $DIR"; exit 1; }
DIR="$(cd "$DIR" && pwd)"

python3 -I - "$ACTION" "$DIR" "$HERE" "${PORT:-8081}" <<'EOF'
import json, os, sys
action, d, here, port = sys.argv[1:]
path = os.path.join(d, ".claude", "settings.local.json")
cfg = {}
if os.path.exists(path):
    with open(path) as f:
        cfg = json.load(f)
MODEL = "qwen4-35b-a3b"
ENV = {
    "ANTHROPIC_BASE_URL": f"http://127.0.0.1:{port}",
    "ANTHROPIC_MODEL": MODEL,
    "ANTHROPIC_DEFAULT_OPUS_MODEL": MODEL,
    "ANTHROPIC_DEFAULT_SONNET_MODEL": MODEL,
    "ANTHROPIC_DEFAULT_HAIKU_MODEL": MODEL,
    "ANTHROPIC_DEFAULT_FABLE_MODEL": MODEL,
    "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",  # no telemetry/updates traffic from this folder
    "CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS": "1",    # strip Anthropic-only beta fields
    "CLAUDE_CODE_AUTO_COMPACT_WINDOW": "100000",      # server has 131072; compact before it fills
    "CLAUDE_CODE_MAX_OUTPUT_TOKENS": "16384",
    # Claude Code sends an effort level, which llama.cpp turns into Qwen4's reasoning effort. The model
    # accepts only off/low/high/xhigh: low = brief thinking per turn (default "high" thinks much longer).
    # Don't pick "medium" or "max" with /effort in these sessions: the model's template rejects them.
    "CLAUDE_CODE_EFFORT_LEVEL": "low",
}
HELPER = os.path.join(here, "tools", "print-api-key.sh")
env = cfg.get("env", {})
if action == "status":
    on = env.get("ANTHROPIC_BASE_URL") == ENV["ANTHROPIC_BASE_URL"]
    print(f"{d}: local model {'ON' if on else 'OFF'}")
    sys.exit(0)
if action == "on":
    env.update(ENV)
    cfg["env"] = env
    cfg["apiKeyHelper"] = HELPER
else:
    for k in ENV:
        env.pop(k, None)
    if env:
        cfg["env"] = env
    else:
        cfg.pop("env", None)
    if cfg.get("apiKeyHelper") == HELPER:
        del cfg["apiKeyHelper"]
os.makedirs(os.path.dirname(path), exist_ok=True)
with open(path, "w") as f:
    json.dump(cfg, f, indent=2)
    f.write("\n")
print(f"{d}: local model {action.upper()}  ({path})")
EOF
[ "$ACTION" = status ] || echo "Open a NEW Claude Code session in that folder for this to take effect."
