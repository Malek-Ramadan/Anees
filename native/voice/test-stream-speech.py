#!/usr/bin/env python3
"""Exercise the PCM helper with public test audio, silence and cancellation."""

import json
from pathlib import Path
import queue
import subprocess
import sys
import threading


def main():
    root = Path(__file__).resolve().parents[2]
    helper = root / (sys.argv[1] if len(sys.argv) > 1 else "Anees.app/Contents/Helpers/QwenSpeech")
    sample = root / "build-native/whisper.cpp-1.9.6/samples/jfk.wav"
    pcm = subprocess.check_output([
        "ffmpeg", "-nostdin", "-v", "error", "-i", str(sample),
        "-ac", "1", "-ar", "16000", "-f", "f32le", "-"
    ])
    assert len(pcm) <= 1_920_000
    with subprocess.Popen([str(helper), "--stream"], cwd=root, stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as process:
        events = queue.Queue()

        def read_events():
            for line in process.stdout:
                events.put(json.loads(line))

        threading.Thread(target=read_events, daemon=True).start()

        def wait(kind, identifier=None):
            while True:
                row = events.get(timeout=90)
                if row.get("type") == "error":
                    raise RuntimeError(row.get("error"))
                if row.get("type") == kind and row.get("id") == identifier:
                    return row

        def command(line, data=b""):
            process.stdin.write(line.encode("ascii") + b"\n" + data)
            process.stdin.flush()

        def send_audio(identifier, data):
            for offset in range(0, len(data), 65536):
                chunk = data[offset:offset + 65536]
                command(f"pcm {identifier} {len(chunk)}", chunk)

        try:
            wait("ready")
            command("start silent")
            send_audio("silent", bytes(64000))
            command("finish silent")
            assert wait("final", "silent")["text"] == ""
            command("start drop")
            send_audio("drop", pcm[:65536])
            command("cancel drop")
            wait("cancelled", "drop")
            command("start speech")
            send_audio("speech", pcm)
            command("finish speech")
            reply = wait("final", "speech")["text"].lower()
            assert "country" in reply, "Expected public JFK clip transcript"
            command("quit")
            assert process.wait(timeout=10) == 0
        finally:
            if process.poll() is None:
                process.terminate()
    print("PCM stream silence, cancellation and recognition passed")


if __name__ == "__main__":
    main()
