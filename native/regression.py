#!/usr/bin/env python3
"""Run local, single-user tests one model at a time and retain the outputs."""
import argparse
from pathlib import Path
import math
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from tools.m4.bench import PROMPTS

BUILD = ROOT / "build-native"


def generate(name, prompt, args):
    cmd = [str(BUILD / "qwen"), *args]
    result = subprocess.run(cmd, cwd=ROOT, input=prompt, text=True, capture_output=True)
    (BUILD / (name + ".log")).write_text(result.stderr)
    (BUILD / (name + ".txt")).write_text(result.stdout)
    print(result.stderr, flush=True)
    result.check_returncode()
    return result.stdout, result.stderr


def speed(log):
    pairs = re.findall(r"generated (\d+) in ([\d.]+) s,", log)
    if len(pairs) != len(PROMPTS):
        raise RuntimeError("Missing replies in benchmark output")
    return sum(int(n)-1 for n, _ in pairs) / sum(float(t) for _, t in pairs)


def generation(stochastic=False):
    prompts = "\n/clear\n".join(PROMPTS.values()) + "\n/exit\n"
    args = ["--tokens", "256", "--seed", "1"]
    if not stochastic:
        args.append("--greedy")
    tag = "sampled" if stochastic else "greedy"
    normal, log = generate(tag, prompts, args)
    print(f"pooled {speed(log):.2f} tokens/s", flush=True)
    plain, log = generate(tag+"-plain", prompts, [*args, "--draft", "0", "--no-lookup"])
    print(f"without proposals {speed(log):.2f} tokens/s")
    if plain != normal:
        raise SystemExit("Generation diverged. Check saved answers.")
    print("All four answers agree byte for byte.")


def edit():
    source = (ROOT / "tools/make_ple_only.py").read_text().split("def main():")[0].strip()
    target = source.replace("class Reader:", "class HeaderReader:").replace("r = Reader(f)", "r = HeaderReader(f)")
    prompt = ("Rename the class Reader to HeaderReader including its use. Return the entire file, keeping all "
              "other characters unchanged. Do not add markdown or commentary.\n\n" + source)
    extra = "A placeholder sentence to fill the context. " * 40
    follow = "Based on our previous code exchange, what was the original class name, and what is the new class name? Reply with only the names joined by an arrow."
    reply, log = generate("rename", "/paste\n" + prompt + "\n/end\n" + extra + follow + "\n/exit\n",
                          ["--greedy", "--tokens", "1500"])
    result, names = reply.rstrip().rsplit("\n", 1)
    if result != target or not re.fullmatch(r"Reader\s*(->|→)\s*HeaderReader", names):
        raise SystemExit("Unexpected edit or follow-up. Inspect build-native/rename.txt.")
    if int(re.findall(r"context (\d+)/", log)[-1]) <= 2051:
        raise SystemExit("Test did not reach the sparse attention path")
    print("Exact file and correct follow-up across the sparse attention threshold.")


def scores():
    def read(name):
        data = [s.split() for s in (BUILD / (name + ".tsv")).read_text().splitlines()]
        if len(data) != 4096:
            raise ValueError("Incomplete evaluation")
        losses = [float(x[2]) for j, x in enumerate(data) if 256 <= j % 512 < 511]
        if not all(map(math.isfinite, losses)):
            raise ValueError("Nonfinite evaluation")
        print(f"{name} perplexity {math.exp(sum(losses)/len(losses)):.5f}")
        return [row for row in data if row[1] != "-1"]
    actual = read("native")
    for name in ("reference", "reference-small"):
        ref = read(name)
        if [x[0] for x in ref] != [x[0] for x in actual]:
            raise ValueError("Test sequences differ")
        same = sum(a[1] == b[1] for a, b in zip(ref, actual))
        print(f"Native top-one agreement {same}/{len(ref)} ({same/len(ref):.2%})")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("suite", choices=("greedy", "sampled", "edit", "scores"))
    name = parser.parse_args().suite
    if name == "scores":
        scores()
    elif name == "edit":
        edit()
    else:
        generation(name == "sampled")
