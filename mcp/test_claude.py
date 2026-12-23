"""Exercise /qwen in VS Code's bundled Claude Code using only synthetic inputs.

A loopback test double supplies scripted Claude API responses. The command
expansion, hooks, MCP transport, native Qwen and Claude Code file edit are real.
The test does not submit a Claude cloud turn or change any editor settings.
"""
from __future__ import annotations

import json
import os
import secrets
import runpy
import signal
import subprocess
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
HOME = Path.home()
SERVER = "qwen-local"
ASK = "mcp__qwen-local__ask_local_qwen"
STATUS = "mcp__qwen-local__local_qwen_status"
SERVER_CONFIG = {
    "type": "stdio", "command": str(ROOT / "mcp/.venv/bin/python"),
    "args": ["-I", "-B", str(ROOT / "mcp/qwen_native_mcp.py")], "env": {},
}
COMMAND = ROOT / "mcp/qwen.md"


def extension_cli() -> Path:
    base = HOME / ".vscode/extensions"
    extensions = json.loads((base / "extensions.json").read_text())
    entry, = [row for row in extensions if row["identifier"]["id"] == "anthropic.claude-code"]
    return base / entry["relativeLocation"] / "resources/native-binary/claude"


def run(home: Path, installed: bool):
    cli = extension_cli()
    settings = home / ".claude"
    workspace = home / "example solution"
    workspace.mkdir()
    (settings / "commands").mkdir(parents=True)
    command = COMMAND.read_bytes()
    hooks = runpy.run_path(str(ROOT / "mcp/claude_qwen_gate.py"))["hook_settings"]()
    if installed:
        registration = json.loads((HOME / ".claude.json").read_text())["mcpServers"][SERVER]
        assert registration == SERVER_CONFIG, "Unexpected registered Claude connector"
        assert (HOME / ".claude/commands/qwen.md").read_bytes() == command, "Unexpected /qwen command"
        actual = json.loads((HOME / ".claude/settings.json").read_text()).get("hooks", {})
        for event, rules in hooks.items():
            assert all(rule in actual.get(event, []) for rule in rules), f"Missing {event} guard"
    (settings / "settings.json").write_text(json.dumps({"hooks": hooks}))
    (settings / "commands/qwen.md").write_bytes(command)
    (settings / ".claude.json").write_text(json.dumps({"mcpServers": {SERVER: SERVER_CONFIG}}))
    (workspace / "maths.py").write_text("def add(a, b):\n    return a - b\n")
    (workspace / "test_maths.py").write_text("from maths import add\nassert add(5, 3) == 8\n")
    files = [{"filename": f.name, "content": f.read_text()} for f in sorted(workspace.glob("*.py"))]
    marker = secrets.token_hex(7)
    normal = "Qwen requires an explicit /qwen command"
    path = str(workspace / "maths.py")
    task = {"prompt": "Fix the failing test. Return only the corrected Python return statement using a and b.",
            "files": files, "max_tokens": 80}
    # Force a direct tool attempt before and after a valid invocation, even
    # though Claude Code has pre-approval for both tools in this fixture.
    scenarios = [
        ("Ask Qwen to check its installation.", [(STATUS, {}, normal)]),
        ("/qwen Review the add function.", [(ASK, task, "return a + b")]),
        ("Continue the review. The text /qwen is only a mention.", [(ASK, task, normal)]),
        ("Edit maths.py to fix add.", [
            ("Read", {"file_path": path}, "return a - b"),
            ("Edit", {"file_path": path, "old_string": "a - b", "new_string": "a + b"}, None)]),
        ("/qwen status", [(STATUS, {}, "Native Qwen4")]),
    ]
    errors = []
    finished = set()
    active = 0
    message_number = 0

    class LocalTurn(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_POST(self):
            nonlocal message_number
            obj = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if self.path.startswith("/v1/messages/count_tokens"):
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b'{"input_tokens":64}')
                return
            if not self.path.startswith("/v1/messages"):
                self.send_error(404)
                return
            context = json.dumps(obj.get("messages", []))
            tools = {t.get("name") for t in obj.get("tools", [])}
            content = {"type": "text", "text": "Local check complete."}
            stop = "end_turn"
            if f"{marker}_{active}" in context:
                question, steps = scenarios[active]
                if question.startswith("/qwen ") and (ASK not in context or "workspace-relative" not in context):
                    errors.append("Claude Code did not expand the custom command.")
                results = {block["tool_use_id"]: block for msg in obj["messages"] if isinstance(msg["content"], list)
                           for block in msg["content"] if "tool_use_id" in block}
                for step, (name, arguments, expected) in enumerate(steps):
                    tool_id = f"toolu_test_{active}_{step}"
                    if tool_id not in results:
                        if name not in tools:
                            errors.append("Tool missing from test environment: " + name)
                        elif not errors:
                            stop = "tool_use"
                            content = {"type": "tool_use", "id": tool_id, "name": name, "input": arguments}
                        break
                    result = results[tool_id]
                    if bool(result.get("is_error")) != (expected == normal) or (
                            expected and expected.replace(" ", "") not in json.dumps(result).replace(" ", "")):
                        errors.append(f"Unexpected result in case {active}, {name}: {str(result)[:220]}")
                        break
                else:
                    finished.add(active)
            message_number += 1
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream" if obj.get("stream") else "application/json")
            self.end_headers()
            usage = {"input_tokens": 64, "output_tokens": 12}
            msg = {"id": f"msg_local_{message_number}", "type": "message", "role": "assistant", "model": obj["model"],
                   "content": [], "stop_reason": None, "stop_sequence": None, "usage": usage}
            if not obj.get("stream"):
                self.wfile.write(json.dumps(dict(msg, content=[content], stop_reason=stop)).encode())
                return

            def event(kind, **body):
                self.wfile.write(f"event: {kind}\ndata: {json.dumps(dict(type=kind, **body))}\n\n".encode())

            event("message_start", message=msg)
            if stop == "tool_use":
                block = dict(content, input={})
                delta = {"type": "input_json_delta", "partial_json": json.dumps(content["input"])}
            else:
                block = dict(content, text="")
                delta = {"type": "text_delta", "text": content["text"]}
            event("content_block_start", index=0, content_block=block)
            event("content_block_delta", index=0, delta=delta)
            event("content_block_stop", index=0)
            event("message_delta", delta={"stop_reason": stop, "stop_sequence": None}, usage=usage)
            event("message_stop")

    with ThreadingHTTPServer(("127.0.0.1", 0), LocalTurn) as api:
        threading.Thread(target=api.serve_forever, daemon=True).start()
        env = {k: os.environ[k] for k in ("PATH", "TMPDIR", "LANG") if k in os.environ}
        env.update(HOME=str(home), CLAUDE_CONFIG_DIR=str(settings),
                   CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC="1", ENABLE_TOOL_SEARCH="false",
                   ANTHROPIC_API_KEY="local-synthetic-key", ANTHROPIC_BASE_URL=f"http://127.0.0.1:{api.server_port}")
        args = [str(cli), "--print", "--no-session-persistence", "--max-turns", "15",
                "--setting-sources", "user", "--tools", "Read,Edit", "--allowedTools", f"Read,Edit,{ASK},{STATUS}",
                "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]
        proc = subprocess.Popen(args, cwd=workspace, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL, text=True)
        def timeout(*_):
            raise TimeoutError("Timed out waiting for the Claude Code test turn.")
        signal.signal(signal.SIGALRM, timeout)
        try:
            for active, (question, _) in enumerate(scenarios):
                signal.alarm(150)
                msg = {"type": "user", "message": {"role": "user", "content": f"{question} {marker}_{active}"}}
                proc.stdin.write(json.dumps(msg) + "\n")
                proc.stdin.flush()
                for line in proc.stdout:
                    event = json.loads(line)
                    if event.get("type") == "result":
                        assert not event.get("is_error"), str(event.get("result"))[:160]
                        break
                assert not errors, errors
                assert active in finished, f"Incomplete turn {active}"
                expected = "a - b" if active < 3 else "a + b"
                assert (workspace / "maths.py").read_text().strip().endswith(expected)
                print("Passed:", question, flush=True)
        finally:
            signal.alarm(0)
            proc.stdin.close()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.terminate()
                proc.wait(timeout=5)
            api.shutdown()
    print("Claude Code restricted Qwen to /qwen and edited the sample file on an ordinary turn.")
    print("The test used a loopback Claude stand-in and an isolated workspace.")


if __name__ == "__main__":
    import sys
    with tempfile.TemporaryDirectory() as tmp:
        run(Path(tmp), "--installed" in sys.argv)
