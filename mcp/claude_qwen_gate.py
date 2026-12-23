"""Limit Claude Code's Qwen tools to the current user-invoked /qwen prompt.

Only UserPromptExpansion for /qwen and PreToolUse for qwen-local run this hook.
No transcript, code, tool argument or prompt text is stored.
"""
from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import shlex
import sys
import tempfile
import time


def hook_settings():
    script = Path(__file__).resolve()
    # Use shell form with fixed quoted paths for older Claude Code CLIs as well.
    command = shlex.join([str(script.parent / ".venv/bin/python"), "-I", "-B", str(script)])
    return {
        event: [{"matcher": pattern, "hooks": [
            {"type": "command", "command": command, "timeout": 5, "onFailure": "block"}
        ]}]
        for event, pattern in (
            ("UserPromptExpansion", "^qwen$"),
            ("PreToolUse", "^mcp__qwen-local__.*$"),
        )
    }


def authorized(event: dict) -> bool:
    session, prompt = event.get("session_id"), event.get("prompt_id")
    if not all(isinstance(value, str) and value for value in (session, prompt)):
        return False
    cache = Path.home() / "Library/Caches/Qwen4 Local/claude-commands"
    marker = cache / (hashlib.sha256(session.encode()).hexdigest() + ".prompt")
    digest = hashlib.sha256(prompt.encode()).digest()
    if event.get("hook_event_name") == "UserPromptExpansion":
        if (event.get("expansion_type") != "slash_command" or event.get("command_name") != "qwen"
                or event.get("command_source") != "userSettings"):
            return False
        cache.mkdir(mode=0o700, parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile(dir=cache, delete=False) as f:
            f.write(digest)
        os.replace(f.name, marker)
        # The ID comparison, not cache expiration, determines access.
        for old in cache.glob("*.prompt"):
            try:
                if old.stat().st_mtime < time.time() - 86400:
                    old.unlink()
            except OSError:
                pass
        return True
    if (event.get("hook_event_name") != "PreToolUse"
            or event.get("tool_name") not in {"mcp__qwen-local__ask_local_qwen",
                                             "mcp__qwen-local__local_qwen_status"}):
        return False
    try:
        return marker.read_bytes() == digest
    except OSError:
        return False


if __name__ == "__main__":
    try:
        ok = authorized(json.load(sys.stdin))
    except (OSError, ValueError, TypeError, AttributeError):
        ok = False
    if not ok:
        print("Qwen requires an explicit /qwen command for this request. "
              "Continue using Claude's normal tools without Qwen.", file=sys.stderr)
        sys.exit(2)
    # No permission override. Leave the user's normal approval rules in force.
