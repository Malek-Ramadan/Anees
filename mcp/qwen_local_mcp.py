"""MCP server that exposes the local Qwen4-35B-A3B (llama-server) as tools for Claude Code.

Claude stays the main model; this adds the local model as an extra tool ("ask_local_qwen").
Runs over stdio (started by Claude Code itself), so it opens no network port of its own.

Security:
  * only talks to llama-server on 127.0.0.1 (the URL list is checked at start-up);
  * reads the API key from the owner-only ../server-api-key file at call time, never from config;
  * bounds every caller-controlled number (max_tokens, temperature, prompt size).
"""

from __future__ import annotations

import os
from pathlib import Path
from urllib.parse import urlparse

import httpx
from mcp.server.fastmcp import FastMCP

HERE = Path(__file__).resolve().parent
KEY_FILE = Path(os.environ.get("QWEN_API_KEY_FILE", HERE.parent / "server-api-key"))
# server-fast.sh / server.sh listen on 8080, server-claude.sh on 8081: use whichever is running.
BASE_URLS = [u.strip().rstrip("/") for u in os.environ.get(
    "QWEN_BASE_URLS", "http://127.0.0.1:8080,http://127.0.0.1:8081").split(",") if u.strip()]
for _u in BASE_URLS:
    _p = urlparse(_u)
    if _p.scheme != "http" or _p.hostname not in ("127.0.0.1", "localhost", "::1"):
        raise SystemExit(f"QWEN_BASE_URLS must point at this Mac only (127.0.0.1), got: {_u}")

MAX_PROMPT_CHARS = 400_000  # ~100K tokens; the servers' own context limits apply as well
START_HINT = ("No local Qwen server is running. Start one in a Terminal: "
              "~/qwen4-ipad-test/server-fast.sh (fast) or ~/qwen4-ipad-test/server.sh (4-bit quality).")

mcp = FastMCP("qwen-local")


def _key() -> str:
    try:
        return KEY_FILE.read_text().strip()
    except OSError as e:
        raise RuntimeError(f"cannot read API key file {KEY_FILE}: {e.strerror}") from None


async def _find_server(client: httpx.AsyncClient) -> str | None:
    for base in BASE_URLS:
        try:
            r = await client.get(f"{base}/health", timeout=3)
            if r.status_code == 200:
                return base
        except httpx.HTTPError:
            continue
    return None


@mcp.tool()
async def ask_local_qwen(
    prompt: str,
    system: str | None = None,
    max_tokens: int = 2048,
    temperature: float = 0.7,
    think: bool = False,
) -> str:
    """Ask the LOCAL Qwen4-35B-A3B model (running on this Mac, fully offline) and return its answer.

    Use when the user asks for the local model / Qwen / "offline" model, or wants a second opinion
    from it. Include all needed context (file contents, code) in `prompt`: the local model cannot
    see files or the conversation. It is much weaker than Claude: verify its answers.

    Args:
        prompt: The full request, including any code or text it needs.
        system: Optional system instruction.
        max_tokens: Answer length limit (1-8192). ~40 tokens/s with the fast server.
        temperature: 0-1.5. Use 0 for deterministic answers.
        think: Let the model reason step by step first (better on hard problems, much slower).
    """
    if not prompt.strip():
        raise ValueError("prompt is empty")
    if len(prompt) + len(system or "") > MAX_PROMPT_CHARS:
        raise ValueError(f"prompt too long (max {MAX_PROMPT_CHARS} characters)")
    max_tokens = max(1, min(int(max_tokens), 8192))
    temperature = max(0.0, min(float(temperature), 1.5))

    messages = ([{"role": "system", "content": system}] if system else []) + [
        {"role": "user", "content": prompt}]
    body = {
        "messages": messages,
        "max_tokens": max_tokens,
        "temperature": temperature,
        "top_p": 0.95 if think else 0.8,
        "top_k": 20,
        "chat_template_kwargs": {"enable_thinking": bool(think)},
    }
    async with httpx.AsyncClient() as client:
        base = await _find_server(client)
        if base is None:
            return START_HINT
        r = await client.post(
            f"{base}/v1/chat/completions", json=body,
            headers={"Authorization": f"Bearer {_key()}"},
            timeout=httpx.Timeout(900, connect=5),
        )
        if r.status_code != 200:
            return f"Local Qwen server error {r.status_code}: {r.text[:500]}"
        data = r.json()
    choice = data["choices"][0]
    answer = (choice.get("message") or {}).get("content") or ""
    t = data.get("timings") or {}
    stats = ""
    if t:
        stats = (f"\n\n[local Qwen via {base}: {t.get('predicted_n', '?')} tokens at "
                 f"{t.get('predicted_per_second', 0):.1f} tok/s"
                 f"{', cut off at max_tokens' if choice.get('finish_reason') == 'length' else ''}]")
    return answer.strip() + stats


@mcp.tool()
async def local_qwen_status() -> str:
    """Report whether a local Qwen server is running on this Mac, and which one."""
    async with httpx.AsyncClient() as client:
        base = await _find_server(client)
        if base is None:
            return START_HINT
        try:
            r = await client.get(f"{base}/props", headers={"Authorization": f"Bearer {_key()}"}, timeout=5)
            props = r.json() if r.status_code == 200 else {}
        except (httpx.HTTPError, ValueError):
            props = {}
    model = Path(str(props.get("model_path", "unknown"))).name
    n_ctx = (props.get("default_generation_settings") or {}).get("n_ctx", "?")
    return f"Local Qwen server running at {base}: model {model}, context {n_ctx} tokens."


if __name__ == "__main__":
    mcp.run()  # stdio transport
