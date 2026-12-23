#!/usr/bin/env python3
"""Measure actual one-user generation on an isolated Mac Metal server."""
import argparse
import http.client
import json
import os
from pathlib import Path
import re
import shutil
import socket
import subprocess
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[2]
PROMPTS = {
    "science": "Write a detailed explanation of how photosynthesis works, covering the light-dependent reactions, the Calvin cycle, and why plants are green.",
    "code": "Write a Python function that parses a CSV file of transactions, groups them by month, and returns the total per category. Explain each step.",
    "history": "Describe the causes and consequences of the fall of the Western Roman Empire in a few paragraphs.",
    "travel": "Plan a three-day trip to Kyoto for a first-time visitor, with morning, afternoon and evening suggestions.",
}


class LocalConnection(http.client.HTTPConnection):
    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(self.timeout)
        self.sock.connect(self.path)


def request(path, payload=None):
    client = LocalConnection("localhost", timeout=100)
    client.path = path
    try:
        if payload is None:
            client.request("GET", "/health")
        else:
            client.request("POST", "/v1/chat/completions", json.dumps(payload),
                           {"Content-Type": "application/json"})
        reply = client.getresponse()
        body = reply.read()
        if reply.status == 503 and payload is None:
            return {}
        if not body.startswith(b"{"):
            raise RuntimeError((reply.status, body[:200]))
        data = json.loads(body)
        if reply.status != 200 and payload is not None:
            raise RuntimeError(data)
        return data
    finally:
        client.close()


def resources():
    pressure = subprocess.check_output(["memory_pressure", "-Q"], text=True)
    swap = subprocess.check_output(["sysctl", "-n", "vm.swapusage"], text=True)
    return dict(free_pct=int(re.search(r"(\d+)%", pressure)[1]),
                disk_gib=round(shutil.disk_usage(ROOT).free / 2**30, 2),
                swap_mib=float(re.search(r"used =\s*([.\d]+)M", swap)[1]))


def guard(process, done):
    while not done.wait(3):
        stats = resources()
        if stats["free_pct"] <= 6 or stats["disk_gib"] < 5:
            print("Stopping benchmark for memory or disk pressure", stats, flush=True)
            process.terminate()
            return


def run(profile, suite, n):
    env = os.environ.copy()
    name, _, draft = profile.partition("-")
    if draft:
        env["DRAFT"] = str(int(draft))
    log = ROOT / "build-m4" / f"bench-{profile}-{suite}.log"
    start = time.monotonic()
    print(profile, resources(), flush=True)
    with tempfile.TemporaryDirectory(dir="/tmp") as tmp, log.open("w") as f:
        path = tmp + "/llm.sock"
        mode = {"ppl": "ppl", "cli": "chat"}.get(suite, "bench")
        env["TOKENS"] = str(n)
        value = PROMPTS["code"] if suite == "cli" else path
        proc = subprocess.Popen(["./qwen-m4.sh", mode, name, value], cwd=ROOT,
                                env=env, stdout=f, stderr=f)
        done = threading.Event()
        threading.Thread(target=guard, args=(proc, done), daemon=True).start()
        try:
            if suite in ("ppl", "cli"):
                status = proc.wait(180)
                print(log.read_text()[-1200:])
                if status:
                    raise RuntimeError("Local test failed. See " + str(log))
                return
            while proc.poll() is None and time.monotonic() - start < 125:
                try:
                    if request(path).get("status") == "ok":
                        break
                except OSError:
                    pass
                time.sleep(.25)
            else:
                raise RuntimeError("Server exited or timed out. See " + str(log))
            print(f"Loaded in {time.monotonic()-start:.2f}s", resources(), flush=True)
            prompts = dict(PROMPTS) if suite != "edit" else {}
            if suite in ("edit", "all"):
                source = (ROOT / "tools/make_ple_only.py").read_text().split("def main():")[0].strip()
                target = source.replace("class Reader:", "class HeaderReader:").replace("r = Reader(f)", "r = HeaderReader(f)")
                prompts["edit"] = ("Rename the class Reader to HeaderReader including its use. "
                                   "Return the entire file, keeping all other characters unchanged. "
                                   "Do not add markdown or commentary.\n\n" + source)
            rows = []
            for task, prompt in prompts.items():
                payload = {"messages": [{"role": "user", "content": prompt}], "temperature": 0,
                           "seed": 1, "cache_prompt": False, "max_tokens": 1500 if task == "edit" else n}
                before = time.monotonic()
                data = request(path, payload)
                wall = time.monotonic() - before
                output = data["choices"][0]["message"]["content"]
                t = data["timings"]
                row = {"profile": profile, "suite": suite, "task": task, "wall_s": round(wall, 3),
                       **t, "output": output, **resources()}
                if task == "edit":
                    row["correct"] = output == target
                rows.append(row)
                print(f"{task}: prompt {t['prompt_per_second']:.1f}, decode {t['predicted_per_second']:.2f} t/s "
                      f"({t['predicted_n']} tokens), {wall:.2f}s total, accepted "
                      f"{t.get('draft_n_accepted',0)}/{t.get('draft_n',0)} "
                      f"exact edit={row.get('correct','-')}", repr(output[:85]), flush=True)
                with (ROOT / "build-m4" / "results.jsonl").open("a") as results:
                    print(json.dumps(row), file=results)
            normal = [r for r in rows if r["task"] != "edit"]
            if normal:
                total = sum(r["predicted_n"] - 1 for r in normal)
                seconds = sum(r["predicted_ms"] for r in normal)/1000
                print(f"{profile} pooled fresh decode {total/seconds:.2f} t/s", flush=True)
        finally:
            done.set()
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(12)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("profiles", nargs="+", help="base dense short code edit preserve mtp-2")
    parser.add_argument("--suite", choices=["fresh", "all", "edit", "ppl", "cli"], default="fresh")
    parser.add_argument("--tokens", type=int, default=256)
    args = parser.parse_args()
    devices = subprocess.check_output([ROOT / "build-m4/bin/llama-server", "--list-devices"], text=True)
    if "MTL0" not in devices:
        raise SystemExit("Metal unavailable. Run on the Mac with GPU access.")
    for p in args.profiles:
        if not re.fullmatch(r"base|preserve|dense|code|(?:mtp|edit|short)(?:-[0-9]+)?", p):
            parser.error("unknown profile")
        run(p, args.suite, args.tokens)
