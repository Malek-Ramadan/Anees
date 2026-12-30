# Terminal, coding assistants and servers

## Choosing how to run Anees

For questions about Anees itself, use the Mac app. The app combines its local wiki with a chat interface, optional saved memories, file attachments, web retrieval and conversation history. The native terminal tools run the Qwen4 engine directly. The Muse and Gemma selectors are in the Mac apps. They have their own in-process conversation and do not load the app’s wiki, settings or saved chats.

The native Model Context Protocol (MCP) connector lets a coding assistant ask the IQ3 engine for a second opinion. It runs over standard input and output. The native `--serve` mode (`./server-native.sh`) exposes the custom Metal Qwen4 engine over a loopback-only OpenAI-compatible HTTP API for VS Code coding agents such as Cline. The optional llama.cpp launchers provide a separate browser interface, HTTP APIs and other terminal experiments. Anees works without starting any of those servers.

## Starting a terminal chat

From the project directory, `./qwen-4bit.sh` defaults to Q4_K_M and `./qwen-native.sh` defaults to IQ3. Both default to Hybrid independently of the Mac app preferences. The launchers select `build-native/q4/qwen` and `build-native/qwen` respectively. Each script changes to the project directory and builds its edition if the binary is missing. Use `--help` to inspect the options in `native/main.mm`.

In an interactive session, type a question and press Return. For multiple lines, type `/paste`, enter the text and finish with `/end` on its own line. Use `/clear` to reset the conversation and `/exit` to quit. For a single request, pass a question explicitly.

```bash
./qwen-4bit.sh --prompt "Explain recursion using a short example."
```

## Piping text into scripts

Use `--stdin` for one multiline request and `--final-only` for the final answer on standard output. This pair is useful when the request already exists in a file. Passing sensitive text through `--prompt` can expose it in command arguments or shell history.

```bash
./qwen-native.sh --stdin --greedy --final-only < question.txt
```

Diagnostics still go to standard error. With `--final-only`, a context error returns exit status 2 and a resource pause returns 3, including a preload rejected at startup. Watch for `reply-truncated` on standard error even on success. It signals that the answer hit a limit. `native/reply.h` separates reasoning from final text using token IDs, so literal example tags can survive in the answer.

## Controlling generation from the command line

- `--ctx N` sets a context of 16 to 32,768 tokens. Prior turns, the message template, new input and output share this space.
- `--tokens N` caps one reply, including reasoning. Without it, generation can use the remaining context.
- `--think` enables reasoning with a default budget of 2,048 tokens. `--think-budget N` enables it and sets a different cap. The model reserves a closing marker and at least as much room for the answer as for reasoning.
- `--seed N` fixes the sampling seed. `--greedy` selects the highest scoring token.
- `--quant iq2`, `--quant iq3` or `--quant q4_k_m` selects a validated, installed layout. `--load hybrid` streams weights. `--load core` preloads all except Engram and `--load full` includes Engram too. All use Metal. For example, try `./qwen-4bit.sh --quant iq2 --load hybrid --prompt "Explain a rainbow."`
- `--serve` starts the loopback-only OpenAI-compatible HTTP API on `127.0.0.1` (`--port N`, default `8083`), with optional `--api-key-file PATH` and `--model-name NAME` (default `qwen4-35b-a3b`).
- `--eval` writes the selected format’s report to `build-native/q4/native.tsv` for Q4_K_M, `build-native/native.tsv` for IQ3 or `build-native/iq2/native.tsv` for IQ2. It requires `build-native/reference.tsv`.
- `--no-spare` disables the optional Hybrid cache for the selected quantization. `--draft 0` disables prediction-head proposals. Use `--no-lookup` as well to disable proposed continuations copied from earlier tokens.

## Using the native OpenAI API in VS Code and Cline

`./server-native.sh` runs the custom native Metal Qwen4 engine (`build-native/qwen` for IQ3 by default, or `build-native/q4/qwen` with `--q4`) as a local OpenAI-compatible server on `http://127.0.0.1:8083/v1`. It accepts `--quant`, `--load`, `--think`, `--think-budget`, `--ctx`, `--port`, `--model-name` and `--no-auth`, binds only to `127.0.0.1`, and protects `/v1` routes with the owner-only `server-api-key` file via `Authorization: Bearer` or `x-api-key`.

```bash
./server-native.sh
```

In VS Code extensions such as Cline, Roo Code or Continue, choose **OpenAI Compatible**, set the Base URL to `http://127.0.0.1:8083/v1`, Model ID to `qwen4-35b-a3b`, Context Window to `32768`, and paste the key from `server-api-key` (`pbcopy < server-api-key`). The server (`native/openai-server.h`) implements `/health`, `/v1/models` and streaming or non-streaming `/v1/chat/completions`, including usage reporting, `reasoning_content`, stop sequences, client-disconnect cancellation, Qwen4 native tool calling (`<tool_call>`), and automatic KV/GDN prefix reuse across consecutive agent turns while keeping weights warm. All inference stays on this Mac and request bodies are not logged or added to Anees chat history.

## Opening a Mac draft from Terminal

A launcher can prefill an editable question without sending it to the model. The following command opens another instance of the main app with Think selected.

```bash
open -n "Anees.app" --args --think --prefill "How does your Metal engine load experts?"
```

`prepareDraft` in `native/mac.mm` fills the text field and refreshes the preview. Review the message and press Command-Return to submit it. To target the IQ3 edition, substitute `"Anees IQ3.app"`. Both editions share saved conversations and memories. Enter confidential text directly in the window to keep it out of shell history.

## How the native MCP connector works

`mcp/qwen_native_mcp.py` exposes two tools. `local_qwen_status` checks that the IQ3 executable and expected model files exist. It skips loading weights. `ask_local_qwen` starts `build-native/qwen` with `--stdin --final-only --greedy` for each request. It accepts a question, optional file excerpts, `think` and an optional `max_tokens` limit. Each excerpt carries a single-line filename label and actual source text.

The bridge rejects formatted requests above 512 KiB. The model’s 32,768-token limit still applies. A shared file lock allows one native bridge request at a time across clients. A busy error means another call is running. Let it finish, then retry. Starting a browser server or opening the Mac app is unnecessary.

## Setting up or repairing the native connector

Build IQ3 with `./build-native.sh` even if you usually chat in the 4-bit app. The connector checks for `build-native/qwen` and the IQ3 core, PLE and Q8 prediction head. Use the project’s `mcp/.venv/bin/python` environment with the Python MCP SDK, AnyIO and Pydantic. Check that its imports work before troubleshooting an editor.

```bash
mcp/.venv/bin/python -I -B -c 'import anyio, pydantic, mcp.server.fastmcp'
```

Register a standard input/output server that starts that interpreter with `-I -B` and the path to `mcp/qwen_native_mcp.py`. Use paths that resolve from the editor’s working directory. The two client tests show the expected registrations. Refresh the extension or start a new session after changes.

## Using Codex for a second opinion

The project’s Codex configuration uses the name `qwen_native`. Check it with `codex mcp get qwen_native`. A typical request is “Ask local Qwen to review this function and its test failure. Verify the result before changing anything.” Codex selects excerpts and takes responsibility for editing and testing. The local tool receives only the submitted material and cannot open a project path by itself.

`mcp/test_codex.py` contains a sample stdio registration using the project’s Python environment. Its smoke test requires Codex on the command path, Python with `tomllib` and the native IQ3 build. It starts a temporary Codex app server and exercises a two-file example without a hosted chat turn.

```bash
mcp/.venv/bin/python -I -B mcp/test_codex.py
```

## Using Claude Code with the slash command

For the native integration, check `claude mcp get qwen-local`. With the project’s command and hooks installed, type `/qwen status` or `/qwen Review this change for edge cases.` Each new request for local help needs a fresh `/qwen` command. Claude handles ordinary messages and uses its own permissions for changes.

`mcp/qwen.md` supplies the user command. Changes to this template trigger a review of this chapter. `mcp/claude_qwen_gate.py` checks the session and prompt IDs when the command expands and before a Qwen tool runs. The hook caches hashed identifiers. The installed configuration can be tested using the VS Code Claude Code extension, a temporary home directory and scripted loopback responses.

```bash
mcp/.venv/bin/python -I -B mcp/test_claude.py --installed
```

## Privacy when a coding assistant calls Qwen

Native inference happens on this Mac. The calling assistant may still send its own prompts, workspace context, tool arguments and replies to its configured provider. Keep secrets, personal information and unrelated files out of excerpts. For sensitive work that must stay local, use the native terminal directly or choose Offline in the Mac app.

The native bridge passes source text to the child process through standard input and returns the final answer. It has no access through these tools to prior Anees chats, saved facts, shell commands or web searches. A local suggestion can still be wrong. Ask the caller to inspect the diff and run focused tests before accepting a change.

## Browser chat and local HTTP APIs

The optional server scripts require a compatible `llama-server` on the command path. They bind to `127.0.0.1` and configure an API key from the owner-only `server-api-key` file. Keep that file private and out of shared code. Start only the server needed for the task and press Control-C in its terminal to stop it.

- `./server.sh` starts the Q4_K_M browser interface and API on port 8080 with an 8,192-token context.
- `./server-fast.sh` uses IQ3 and PLE on the same port with a 32,768-token context. The two launchers compete for that port.
- `mcp/qwen_local_mcp.py` is the older HTTP connector. It checks loopback ports 8080 and 8081 by default and calls the first healthy server. Its model and limits depend on that server.

## Running Claude Code against a local backend

`./server-claude.sh` starts a separate IQ3 llama.cpp backend on loopback port 8081 by default. It serves the Messages API with two slots sharing a 131,072-token context pool. This is a different configuration from using `/qwen` for a single second opinion.

`./use-local-model.sh status .` checks the current folder’s configured endpoint. The `on` and `off` actions change that folder’s `.claude/settings.local.json` for new sessions. Review existing overrides first. Enabling replaces the managed settings and disabling removes them. The configured helper reads the local API key when needed. If the port changes, use the same `PORT` for both scripts.

## Other llama.cpp experiments

`./chat.sh` and `./chat-fast.sh` invoke `llama-cli` from the command path with Q4_K_M and IQ3 respectively. These programs have different memory and context settings from the native command line tools. Avoid running several large models simultaneously on a memory-constrained Mac.

`./build-m4.sh` creates a separate experimental build under `build-m4`. `./qwen-m4.sh chat preserve` uses the original IQ3 core and PLE with text reuse. `./qwen-m4.sh chat short` adds a dense overlay and a Q4_0 prediction head. Its server mode defaults to port 8082 with the browser interface disabled. See `QWEN4-M4.md` for the other profiles and their benchmark conditions.

## Run the optional Voice gateway

The source under voice-service supplies the text-only HTTPS gateway for OpenAI or paired Mac mode. Run its mock tests with `python3 -B voice-service/test_server.py`. The gateway requires a trusted TLS certificate, private key and an app token set in the ANEES_VOICE_APP_TOKEN environment variable. For OpenAI, configure OPENAI_API_KEY only on the gateway machine. For paired Mac, supply --local-app with the rebuilt Anees executable. See voice-service/README.md for setup.
