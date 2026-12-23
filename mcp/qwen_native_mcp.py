"""On-demand native Qwen for Claude Code and Codex over MCP stdio."""

from __future__ import annotations

import fcntl
import os
import re
from pathlib import Path

import anyio
from mcp.server.fastmcp import FastMCP
from mcp.types import ToolAnnotations
from pydantic import BaseModel, Field

ROOT = Path(__file__).resolve().parents[1]
ENGINE = ROOT / "build-native/qwen"
MODELS = [
    ROOT / "models" / name
    for name in (
        "Qwen4-35B-A3B-experts-IQ3XXS-IQ3S-core.gguf",
        "ple-iq4nl-from-ggml-org.gguf",
        "mtp-Qwen4-35B-A3B-Q8_0.gguf",
    )
]
LOCAL = ToolAnnotations(readOnlyHint=True, destructiveHint=False, openWorldHint=False)
server = FastMCP("qwen_native", log_level="WARNING")


class Excerpt(BaseModel):
    filename: str = Field(description="A workspace-relative display label, e.g. src/math.py")
    content: str = Field(description="Source text or relevant lines from the open solution. Omit secrets.")


def request_text(prompt: str, files: list[Excerpt] | None) -> str:
    # The engine answers more reliably when the question follows the code.
    parts = []
    for file in files or []:
        if not file.content.strip() or not file.filename.strip() or file.filename.splitlines() != [file.filename]:
            raise ValueError("Provide a single-line filename label and nonempty source text.")
        suffix = Path(file.filename).suffix[1:]
        lang = {"py": "python", "cs": "csharp", "js": "javascript", "ts": "typescript"}.get(suffix, suffix)
        fence = "`" * (1 + max((len(run) for run in re.findall(r"`{3,}", file.content)), default=2))
        source = file.content.rstrip("\n")
        parts.append(f"File {file.filename}\n{fence}{lang if lang.isalnum() else ''}\n{source}\n{fence}")
    parts.append(prompt)
    return "\n".join(parts)


def check_install() -> None:
    if not ENGINE.is_file() or not os.access(ENGINE, os.X_OK):
        raise RuntimeError("Native Qwen is missing. Run ./build-native.sh in the Qwen project.")
    if any(not path.is_file() for path in MODELS):
        raise RuntimeError("One or more native Qwen model files are missing from models/.")


@server.tool(annotations=LOCAL, structured_output=False)
def local_qwen_status() -> str:
    """Check native Qwen without loading weights. In Claude Code only use for the current /qwen command."""
    check_install()
    return ("Native Qwen4 35B-A3B IQ3 and its model files are present. "
            "32,768 tokens shared by input and output. On-demand local Metal inference. "
            "The calling assistant provides the relevant code, edits the solution and runs tests.")


@server.tool(annotations=LOCAL, structured_output=False)
async def ask_local_qwen(prompt: str, files: list[Excerpt] | None = None,
                         think: bool = False, max_tokens: int | None = None) -> str:
    """Ask native Qwen4 on this Mac for a second opinion when the user requests local Qwen.

    In Claude Code only use for the current explicit /qwen command. For all other
    Claude Code turns, work directly using Claude's normal editing and testing tools.
    For coding tasks inspect the open solution first. Pass relevant code in files as
    filename/content pairs and put the specific task or test failure in prompt. Exclude
    secrets. Qwen receives this text, cannot open paths, and has no earlier chat context. Split
    large reviews by component. Treat its reply as suggestions. Verify changes and run
    tests using your workspace tools. Never execute suggestions automatically.

    think enables extra reasoning. Optional max_tokens limits the whole reply including
    reasoning. Without it the remaining 32,768-token context is available.
    """
    if not prompt.strip() or "\x00" in prompt:
        raise ValueError("Provide a nonempty text question and relevant code.")
    request = request_text(prompt, files).encode("utf-8")
    if len(request) > 512 * 1024:
        raise ValueError("Send fewer files or smaller excerpts in one request.")
    check_install()
    args = [str(ENGINE), "--stdin", "--final-only", "--greedy"]
    if think:
        args.append("--think")
    if max_tokens is not None:
        if not (2 if think else 1) <= max_tokens <= 32768:
            raise ValueError("max_tokens must be 1–32768, or at least 2 for Think.")
        args.extend(["--tokens", str(max_tokens)])

    # Protect memory across concurrent IDE windows. Lock only this bridge, never
    # the user's model files. Do not write source text to logs, argv or chat history.
    with Path(__file__).open("rb") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise RuntimeError("Another IDE request is using local Qwen. Try again when it finishes.") from None
        try:
            with anyio.fail_after(3540):
                result = await anyio.run_process(
                    args, cwd=ROOT, input=request, check=False,
                    env={k: os.environ[k] for k in ("HOME", "TMPDIR", "LANG") if k in os.environ},
                )
        except TimeoutError:
            raise RuntimeError("Local Qwen timed out. Use a smaller prompt or reply limit.") from None
    if result.returncode == 2:
        raise RuntimeError("Prompt leaves too little room in the 32,768-token context. Send smaller excerpts.")
    if result.returncode == 3:
        raise RuntimeError("Qwen paused because of memory or disk pressure. Try again later.")
    if result.returncode or not result.stdout.strip():
        raise RuntimeError("Local Qwen returned no usable answer. Check ./qwen-native.sh --check.")
    answer = result.stdout.decode("utf-8", errors="replace")
    if b"reply-truncated" in result.stderr.splitlines():
        answer += "\n\n[Partial answer. Local Qwen reached the reply or context limit.]"
    return answer


if __name__ == "__main__":
    server.run(transport="stdio")
