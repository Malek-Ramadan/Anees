#!/usr/bin/env python3
"""Check the packaged Supertonic helper. Usage: test-speak.py [app path]"""
import json
import struct
import subprocess
import sys
import time
from pathlib import Path

root = Path(__file__).resolve().parents[2]
app = Path(sys.argv[1]) if len(sys.argv) > 1 else root / "Anees.app"
helper = subprocess.Popen([app / "Contents/Helpers/AneesSpeak", root / "models/supertonic-3"],
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env={})


def record():
    number, count = struct.unpack("<II", helper.stdout.read(8))
    pcm = b"" if number == 0 or count == 0xFFFFFFFF else helper.stdout.read(count * 2)
    return number, count, pcm


def ask(line):
    helper.stdin.write(line.encode() + b"\n")
    helper.stdin.flush()
    return record()


assert record()[:2] == (0, 44100)
samples = {
    "en": "Would you like me to open the first video?", "ar": "تحب أفتح لك أول فيديو؟", "fr": "Voulez-vous ouvrir la première vidéo ?",
    "ko": "첫 번째 동영상을 열까요?", "ja": "最初の動画を開きましょうか?", "hi": "क्या मैं पहला वीडियो खोलूँ?",
}
for i, (lang, text) in enumerate(samples.items(), 1):
    start = time.time()
    number, count, pcm = ask(json.dumps({"id": i, "text": text, "lang": lang, "voice": "M1"}))
    peak = max(abs(x) for x in struct.unpack(f"<{count}h", pcm))
    assert number == i and 0.8 < count / 44100 < 8 and peak > 2000, (lang, count, peak)
    print(f"{lang}: {count / 44100:.1f} s of speech in {time.time() - start:.2f} s")
bad = [{"text": "Hi", "lang": "xxx", "voice": "M1"}, {"text": "Hi", "lang": "en", "voice": "../M1"},
       {"text": "Hi", "lang": "en", "voice": "M9"}, {"text": "a" * 601, "lang": "en", "voice": "M1"}, {"text": 5, "lang": "en", "voice": "M1"}]
for i, request in enumerate(bad, 50):
    assert ask(json.dumps({"id": i, **request}))[:2] == (i, 0xFFFFFFFF), request
assert ask("not JSON")[:2] == (0, 0xFFFFFFFF)
assert ask(json.dumps({"id": 90, "text": "…", "lang": "en", "voice": "M1"}))[:2] == (90, 0)
assert ask(json.dumps({"id": 91, "text": "Still working.", "lang": "en", "voice": "F1"}))[1] > 20000
memory = int(subprocess.run(["ps", "-o", "rss=", "-p", str(helper.pid)], capture_output=True, text=True).stdout) // 1024
sockets = subprocess.run(["lsof", "-a", "-p", str(helper.pid), "-i"], capture_output=True, text=True).stdout
assert not sockets and memory < 900, (memory, sockets)
helper.stdin.close()
assert helper.wait(5) == 0
print(f"Voice helper checks passed. Memory: {memory} MB.")
