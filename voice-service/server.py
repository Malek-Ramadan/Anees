#!/usr/bin/env python3
"""Opt-in HTTPS gateway for Anees Voice text turns."""

import argparse
import hmac
import json
import os
import ssl
import subprocess
from pathlib import Path
import threading
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MODEL = "gpt-6.1-terra"
LOCAL_MODELS = {f"{family}.{quant}" for family in ("qwen", "muse") for quant in ("q4", "iq3", "iq2")}
MAX_BODY = 32768
MAX_REPLY = 65536
REQUEST_TIMEOUT = 45


class GatewayError(Exception):
    pass


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        raise GatewayError("Upstream redirect refused.")


def ask_openai(messages, api_key):
    body = json.dumps({
        "model": MODEL,
        "instructions": "You are Anees Voice. Answer concisely in the user's language. "
                        "Do not claim to operate the device. No tools are available.",
        "input": messages,
        "store": False,
        "max_output_tokens": 192,
        "reasoning": {"effort": "none"},
    }).encode("utf-8")
    request = urllib.request.Request(
        "https://api.openai.com/v1/responses", data=body, method="POST",
        headers={"Authorization": "Bearer " + api_key, "Content-Type": "application/json"},
    )
    try:
        with urllib.request.build_opener(NoRedirect()).open(request, timeout=REQUEST_TIMEOUT) as response:
            data = response.read(MAX_REPLY + 1)
        if len(data) > MAX_REPLY:
            raise GatewayError("Provider response exceeds limit.")
        result = json.loads(data)
        if result.get("status") != "completed":
            raise GatewayError("Provider response was incomplete.")
        text = "".join(
            item.get("text", "")
            for message in result.get("output", [])
            if message.get("type") == "message" and message.get("role") == "assistant"
            for item in message.get("content", [])
            if item.get("type") == "output_text"
        )
        if not text.strip() or len(text.encode("utf-8")) > 16384:
            raise GatewayError("Provider returned no bounded answer.")
        return text
    except (urllib.error.URLError, ValueError, TypeError, TimeoutError) as exc:
        raise GatewayError("OpenAI request failed. Check availability, key and limits.") from exc


def validate(body, paired=False):
    if not isinstance(body, dict) or set(body) != ({"messages", "model"} if paired else {"messages"}):
        raise GatewayError("Invalid request.")
    if paired and (not isinstance(body["model"], str) or body["model"] not in LOCAL_MODELS):
        raise GatewayError("Unsupported local model.")
    messages = body["messages"]
    if not isinstance(messages, list) or not 1 <= len(messages) <= 9 or len(messages) % 2 != 1:
        raise GatewayError("Invalid conversation.")
    size = 0
    for index, message in enumerate(messages):
        if not isinstance(message, dict) or set(message) != {"role", "content"}:
            raise GatewayError("Invalid message.")
        if message["role"] != ("user" if index % 2 == 0 else "assistant"):
            raise GatewayError("Invalid message role.")
        content = message["content"]
        if not isinstance(content, str) or not content.strip():
            raise GatewayError("Invalid message text.")
        size += len(content.encode("utf-8"))
    if size > 16384:
        raise GatewayError("Conversation exceeds limit.")
    return messages


def ask_mac(messages, model, executable):
    request = json.dumps({"messages": messages, "model": model}, ensure_ascii=False).encode("utf-8")
    try:
        result = subprocess.run(
            [str(executable), "--voice-relay"], input=request, stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL, timeout=220, check=True,
            env={key: os.environ[key] for key in ("HOME", "TMPDIR", "LANG") if key in os.environ},
        )
        if len(result.stdout) > MAX_REPLY:
            raise GatewayError("Local response exceeds limit.")
        reply = json.loads(result.stdout)
        text = reply.get("text")
        if reply.get("model") != model or not isinstance(text, str) or not text.strip() or len(text.encode("utf-8")) > 16384:
            raise GatewayError("Invalid local response.")
        return text
    except (subprocess.SubprocessError, ValueError, OSError) as exc:
        raise GatewayError("The paired Mac is busy or the selected model is unavailable.") from exc


class Gateway(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, address, token, upstream, paired=False):
        self.token = token
        self.upstream = upstream
        self.paired = paired
        self.active = threading.BoundedSemaphore(1)
        self.recent = []
        self.rate_lock = threading.Lock()
        super().__init__(address, Handler)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def setup(self):
        super().setup()
        self.connection.settimeout(230 if self.server.paired else REQUEST_TIMEOUT + 5)

    def reply(self, status, body):
        data = json.dumps(body, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        try:
            self.wfile.write(data)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def authenticated(self):
        presented = self.headers.get("Authorization", "")
        if not hmac.compare_digest(presented.encode("utf-8"), ("Bearer " + self.server.token).encode("utf-8")):
            self.reply(401, {"error": "Authentication required."})
            return False
        return True

    def do_GET(self):
        if not self.authenticated():
            return
        if self.path != "/voice/v1/capabilities":
            self.reply(404, {"error": "Unknown endpoint."})
            return
        if self.server.paired:
            self.reply(200, {"models": sorted(LOCAL_MODELS), "route": "paired", "max_output_tokens": 192})
        else:
            self.reply(200, {"model": MODEL, "route": "text", "max_output_tokens": 192})

    def do_POST(self):
        if not self.authenticated():
            return
        if self.path != "/voice/v1/turns":
            self.reply(404, {"error": "Unknown endpoint."})
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 < length <= MAX_BODY or self.headers.get_content_type() != "application/json":
                raise GatewayError("Invalid request length or type.")
            body = json.loads(self.rfile.read(length))
            messages = validate(body, self.server.paired)
        except (ValueError, GatewayError, TimeoutError):
            self.reply(400, {"error": "Invalid or oversized conversation."})
            return
        if not self.server.active.acquire(blocking=False):
            self.reply(429, {"error": "Another turn is in progress."})
            return
        try:
            with self.server.rate_lock:
                now = time.monotonic()
                self.server.recent[:] = [stamp for stamp in self.server.recent if now - stamp < 3600]
                if len(self.server.recent) >= 60:
                    self.reply(429, {"error": "Hourly request budget reached."})
                    return
                self.server.recent.append(now)
            model = body["model"] if self.server.paired else MODEL
            text = self.server.upstream(messages, model) if self.server.paired else self.server.upstream(messages)
            self.reply(200, {"text": text, "model": model})
        except GatewayError:
            self.reply(502, {"error": "Provider request failed."})
        finally:
            self.server.active.release()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8443)
    parser.add_argument("--cert", required=True)
    parser.add_argument("--key", required=True)
    parser.add_argument("--local-app", type=Path, help="Serve only local inference using this rebuilt Anees executable.")
    args = parser.parse_args()
    token = os.environ.get("ANEES_VOICE_APP_TOKEN", "")
    api_key = os.environ.get("OPENAI_API_KEY", "")
    if len(token) < 32:
        parser.error("Set ANEES_VOICE_APP_TOKEN (32+ characters) in server environment.")
    if args.local_app:
        executable = args.local_app.resolve()
        if executable.name != "Anees" or not executable.is_file() or not os.access(executable, os.X_OK):
            parser.error("--local-app must point to a rebuilt Anees executable.")
        server = Gateway((args.host, args.port), token, lambda messages, model: ask_mac(messages, model, executable), paired=True)
    else:
        if not api_key:
            parser.error("Set OPENAI_API_KEY for OpenAI mode.")
        server = Gateway((args.host, args.port), token, lambda messages: ask_openai(messages, api_key))
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.load_cert_chain(args.cert, args.key)
    server.socket = context.wrap_socket(server.socket, server_side=True)
    print("Anees Voice HTTPS gateway listening. Request content logging is disabled.", flush=True)
    with server:
        server.serve_forever()


if __name__ == "__main__":
    main()
