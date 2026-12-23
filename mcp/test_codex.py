"""Smoke-test the same Codex app-server that VS Code uses, in a throwaway home.

Run with mcp/.venv/bin/python -I -B mcp/test_codex.py. Starts no cloud turn.
"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import tomllib
import signal

ROOT = Path(__file__).resolve().parents[1]
NAME = "qwen_native"
config = Path(os.environ.get("CODEX_HOME", Path.home() / ".codex")) / "config.toml"
interpreter = ROOT / "mcp/.venv/bin/python"
script = ROOT / "mcp/qwen_native_mcp.py"
section = f"""[mcp_servers.{NAME}]
command = {json.dumps(str(interpreter))}
args = ["-I", "-B", {json.dumps(str(script))}]
cwd = {json.dumps(str(ROOT))}
startup_timeout_sec = 25
tool_timeout_sec = 3600
"""


def probe(home):
    codex = shutil.which("codex")
    assert codex, "Run from the VS Code terminal with codex on PATH."
    code_home = home / ".codex"
    code_home.mkdir()
    workspace = home / "example solution"
    workspace.mkdir()
    (workspace / "maths.py").write_text("def add(a, b):\n    return a - b\n")
    (workspace / "test_maths.py").write_text("from maths import add\nassert add(5, 3) == 8\n")
    content = tomllib.loads(section)["mcp_servers"][NAME]
    if config.exists():
        servers = tomllib.loads(config.read_text()).get("mcp_servers", {})
        if NAME in servers:
            assert servers[NAME] == content, "Registered local server differs from the expected configuration"
    (code_home / "config.toml").write_text(section)
    env = {key: os.environ[key] for key in ("PATH", "LANG", "TMPDIR") if key in os.environ}
    env.update(HOME=str(home), CODEX_HOME=str(code_home))
    # Keep client credentials, real workspaces and all other integrations out of this test.
    proc = subprocess.Popen([codex, "app-server", "--stdio"], cwd=workspace, env=env,
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    seq = 0

    def rpc(method, params, notify=False):
        nonlocal seq
        seq += 1
        message = {"method": method, "params": params}
        if not notify:
            message["id"] = seq
        proc.stdin.write(json.dumps(message)+"\n")
        proc.stdin.flush()
        if notify:
            return
        for line in proc.stdout:
            obj = json.loads(line)
            if obj.get("id") != seq:
                continue
            if "error" in obj:
                raise RuntimeError(f"{method}: {obj['error']['message'][:400]}")
            return obj["result"]
        raise RuntimeError(f"App server exited during {method}")

    def tool(name, args):
        resp = rpc("mcpServer/tool/call", {"threadId": thread, "server": NAME, "tool": name, "arguments": args})
        text = "".join(c["text"] for c in resp["content"] if c.get("type") == "text")
        assert not resp.get("isError"), text[:300]
        return text

    try:
        signal.alarm(150)
        rpc("initialize", {"clientInfo": {"name": "local_integration_check", "version": "1"},
                           "capabilities": {"experimentalApi": True}})
        rpc("initialized", {}, notify=True)
        thread = rpc("thread/start", {"cwd": str(workspace), "ephemeral": True})["thread"]["id"]
        rows = rpc("mcpServerStatus/list", {"threadId": thread, "serverName": NAME})["data"]
        assert len(rows)==1 and not rows[0].get("toolsError"), [r.get("toolsError") for r in rows]
        assert set(rows[0]["tools"]) == {"ask_local_qwen", "local_qwen_status"}, list(rows[0]["tools"])
        print("Codex discovered both local tools.", flush=True)
        assert "Qwen4" in tool("local_qwen_status", {})
        task = ("Fix the failing test by correcting the add function. "
                "Return only the corrected Python return statement using a and b.")
        files = [{"filename":p.name,"content":p.read_text()} for p in sorted(workspace.glob("*.py"))]
        response = tool("ask_local_qwen", {"prompt": task, "files":files, "max_tokens":80})
        assert "returna+b" in response.replace(" ", ""), response[:100]
        assert (workspace / "maths.py").read_text().endswith("a - b\n")
        print("Qwen proposed the correct fix for the two-file example. The tool made no edits.", flush=True)
    finally:
        signal.alarm(0)
        proc.stdin.close()
        try:
            proc.wait(5)
        except subprocess.TimeoutExpired:
            proc.terminate()
            proc.wait(5)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        probe(Path(tmp))
