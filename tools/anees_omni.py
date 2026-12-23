#!/usr/bin/env python3
"""Prepare an optional MiniCPM-o 4.5 model directory for OpenBMB llama.cpp-omni.

The default is a read-only local inventory. --verify hashes every selected GGUF.
Only --download fetches weights. It resumes .part files and never replaces an
existing model. The two LLM quantizations share the nine auxiliary assets.
"""
import argparse
import fcntl
import hashlib
import os
import platform
from pathlib import Path
import shutil
import stat
import subprocess
import sys
from typing import NamedTuple


ROOT = Path(__file__).resolve().parents[1]
DEFAULT_DIR = ROOT / "models/MiniCPM-o-4_5-gguf"
REPOSITORY = "openbmb/MiniCPM-o-4_5-gguf"
REVISION = "47eeee5b877167846601d816a192f9a2ee62fc25"
BACKEND_REVISION = "a64932ec615e1463158129feaf2f0752d0c07a2e"
GIB = 1024 ** 3


class Artifact(NamedTuple):
    name: str
    size: int
    sha256: str

    @property
    def url(self):
        return f"https://huggingface.co/{REPOSITORY}/resolve/{REVISION}/{self.name}"


# Official repository tree and LFS SHA-256 values at REVISION. The Metal
# implementation uses the portable GGUF vision encoder (no Core ML copy).
LANGUAGE = {
    "Q4_K_M": Artifact("MiniCPM-o-4_5-Q4_K_M.gguf", 5026714400,
                "1237a97ee081b8abebc47aa7dad565701e8f5f904cdc92f6723ac4281bbc0932"),
    "Q8_0": Artifact("MiniCPM-o-4_5-Q8_0.gguf", 8707877536,
                "ae6af22ad3b7f1a7bf667922af84b9eb3e2199cc86f402702eaf9b054054788d"),
}
SHARED = (
    Artifact("audio/MiniCPM-o-4_5-audio-F16.gguf", 660167904,
                "d5b188ac7feaf98e17175c3f9bd14bf269301bfd187439fdaa3e3a494fc32ef7"),
    Artifact("token2wav-gguf/encoder.gguf", 151339008,
                "7f8d265da594eaf5e1de2db8f5f1867dbcb0bb75ef5878fadf2952347116f4d0"),
    Artifact("token2wav-gguf/flow_extra.gguf", 13663328,
                "c67611aa7d02500fe395a7798bf0bfdfb55c74d37ba93934ca74d82b4e63f78d"),
    Artifact("token2wav-gguf/flow_matching.gguf", 458250240,
                "eda6069f3edeb5dd3a87fbf2aedb2ddd1b46f3273926c4fcf09b24476a39cab8"),
    Artifact("token2wav-gguf/hifigan2.gguf", 83242816,
                "1b8b3bf5d8d3066aeee4324fdcdd41aefce170d0ee907645858de408d82835c2"),
    Artifact("token2wav-gguf/prompt_cache.gguf", 211613152,
                "81fe6f541ebe0b67db06a1e395df928da47991dc9637c2cf47d6c59d5b979f2c"),
    Artifact("tts/MiniCPM-o-4_5-projector-F16.gguf", 14948640,
                "4b1b5b377358a5e594a304ff6ea5d52df606a9ba7d886c4299d232f0c67dd1fd"),
    Artifact("tts/MiniCPM-o-4_5-tts-F16.gguf", 1157244416,
                "c7be3748a863dd6966ae7eed42600b7f41ca67affb03729ff245247f0e5ea088"),
    Artifact("vision/MiniCPM-o-4_5-vision-F16.gguf", 1095113184,
                "1453678cc4e4fe18de241952962e234f265cb8dda780773526103ab8ba82f421"),
)


def artifacts(quant):
    languages = tuple(LANGUAGE.values()) if quant == "both" else (LANGUAGE[quant],)
    return languages + SHARED


def hardware():
    """Report recommendations independently of whether the files are present."""
    if platform.system() != "Darwin":
        return f"{platform.system()} {platform.machine()}. The Anees Metal build targets Apple silicon."
    try:
        result = subprocess.check_output(
            ["/usr/sbin/sysctl", "-n", "hw.memsize", "machdep.cpu.brand_string"],
            text=True, stderr=subprocess.DEVNULL)
        memory, chip = result.strip().splitlines()
        ram = int(memory) / GIB
    except (ValueError, OSError, subprocess.CalledProcessError):
        return "Mac memory and chip unavailable. Check About This Mac."
    info = f"{chip}, {ram:.0f} GiB unified memory. "
    if not chip.startswith("Apple M") or ram < 16:
        return info + "Below the recommended Apple silicon / 16 GiB configuration."
    if ram < 24 or "Max" not in chip:
        return info + "Test half-duplex first. OpenBMB recommends M4 Max and 24 GB for full-duplex."
    return info + "Measure duplex latency with other large models unloaded."


def file_size(path, partial=False):
    try:
        details = path.lstat()
    except FileNotFoundError:
        return None
    if not stat.S_ISREG(details.st_mode) or (partial and details.st_nlink != 1):
        raise ValueError(f"Expected a regular, unshared staging file or regular model at {path}")
    return details.st_size


def check_size(path, item, partial=False):
    size = file_size(path, partial)
    if size is not None and (size > item.size or (not partial and size != item.size)):
        raise ValueError(f"Wrong byte count for {path}. Move it aside before retrying.")
    return size


def verify(path, item):
    if check_size(path, item) is None:
        raise ValueError(f"Missing {path}")
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for block in iter(lambda: source.read(4 * 1024 * 1024), b""):
            digest.update(block)
    if digest.hexdigest() != item.sha256:
        raise ValueError(f"SHA-256 mismatch for {path}. Move it aside before retrying.")


def staging(path):
    return path.with_name(path.name + ".part")


def remaining(root, items):
    size = 0
    for item in items:
        path = root / item.name
        if path.parent.is_symlink():
            raise ValueError(f"Refusing a linked model directory at {path.parent}")
        if check_size(path, item) is None:
            size += item.size - (check_size(staging(path), item, partial=True) or 0)
    return size


def free_space(root):
    while not root.exists():
        root = root.parent
    return shutil.disk_usage(root).free


def fetch(item, path):
    # Disable curl configuration and require HTTPS across Hugging Face redirects.
    # The final check covers the entire resumed file, including the old prefix.
    subprocess.run([
        "curl", "-q", "--fail", "--location", "--show-error", "--silent",
        "--proto", "=https", "--proto-redir", "=https", "--retry", "3",
        "--connect-timeout", "20", "--speed-limit", "1024", "--speed-time", "120",
        "--max-filesize", str(item.size), "--continue-at", "-",
        "--output", str(path), item.url,
    ], check=True)


def install(root, items):
    root.mkdir(parents=True, exist_ok=True)
    # Lock the destination directory, without leaving lock files or daemons.
    lock = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        needed = remaining(root, items)
        if needed > free_space(root):
            raise ValueError(f"Insufficient free space for {needed:,} remaining bytes.")
        for item in items:
            path = root / item.name
            if path.exists():
                verify(path, item)
                print(f"Verified existing {item.name}", flush=True)
                continue
            path.parent.mkdir(exist_ok=True)
            part = staging(path)
            if check_size(part, item, partial=True) != item.size:
                print(f"Downloading {item.name} ({item.size:,} bytes)", flush=True)
                fetch(item, part)
            verify(part, item)
            # Same-volume atomic, no-clobber publication of this verified file.
            os.link(part, path)
            part.unlink()
            print(f"Verified {item.name}", flush=True)
    finally:
        os.close(lock)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--quant", choices=(*LANGUAGE, "both"), default="Q4_K_M")
    parser.add_argument("--directory", type=Path, default=DEFAULT_DIR,
                        help="model folder in the official Hugging Face layout")
    operation = parser.add_mutually_exclusive_group()
    operation.add_argument("--verify", action="store_true", help="verify every file offline")
    operation.add_argument("--download", action="store_true", help="download and verify the missing GGUF files")
    args = parser.parse_args(argv)
    root = args.directory.expanduser().resolve()
    items = artifacts(args.quant)
    print(f"MiniCPM-o 4.5 {args.quant} at {REVISION}")
    print(f"OpenBMB/llama.cpp-omni reference revision {BACKEND_REVISION}")
    print(hardware())
    print(f"Model directory {root}")
    try:
        additional = remaining(root, items)
        available = free_space(root)
        print(f"{len(items)} files, {sum(i.size for i in items):,} bytes in total, "
              f"{additional:,} bytes left to download, {available:,} bytes free.")
        if args.download:
            install(root, items)
        elif args.verify:
            for item in items:
                verify(root / item.name, item)
                print(f"Verified {item.name}", flush=True)
        else:
            for item in items:
                path = root / item.name
                state = "present" if path.exists() else "staged" if staging(path).exists() else "missing"
                print(f"{state:7} {item.size:13,}  {item.name}")
            print("Size check only. Use --verify for local SHA-256 checks or --download to fetch files.")
            if additional > available:
                raise ValueError("Insufficient disk space for the selected files.")
            return 0
        print("All selected SHA-256 hashes match. Inference has not been tested by this command.")
        return 0
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        print(f"Setup failed. {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
