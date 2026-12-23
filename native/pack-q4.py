#!/usr/bin/env python3
"""Build an optional, disposable Q4_K expert cache. Never modify the source GGUFs."""
import fcntl
import hashlib
import os
from pathlib import Path
import shutil
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from tools.make_ple_only import parse

MODELS = ROOT / 'models'
DEST = ROOT / 'build-native/q4/experts.q4k'
MATRIX = 4096 * 144
HEADER = 16384
SIZE = HEADER + 40 * 256 * 3 * MATRIX
PARTS = ('gate', 'up', 'down')
MAGIC = b'Qwen4-35B-A3B-Q4_K_M/40x256/guD/v1\n'
EXPECTED = 'c89ad6bea5473ac7b2d52af431c02303f5b2b96cff285e14f920876277f346fd'


def direct(file):
    fcntl.fcntl(file, fcntl.F_NOCACHE, 1)
    return file


def digest(file):
    sha = hashlib.sha256()
    while block := file.read(4 << 20):
        sha.update(block)
    return sha.hexdigest()


def pack():
    DEST.parent.mkdir(parents=True, exist_ok=True)
    if DEST.exists():
        raise SystemExit(f'Already present: {DEST}')
    if shutil.disk_usage(DEST.parent).free < SIZE + (10 << 30):
        raise SystemExit('Insufficient disk space for an additional 16.88 GiB and 10 GiB of free space.')
    sums = {name: sha for sha, name in (line.split() for line in (MODELS/'SHA256SUMS').read_text().splitlines())}
    offsets = {}
    for number in (1, 2, 3):
        path = MODELS / f'Qwen4-35B-A3B-Q4_K_M-{number:05}-of-00003.gguf'
        print(f'Checking original shard {number} of 3', flush=True)
        with direct(path.open('rb', buffering=0)) as file:
            if digest(file) != sums[path.name]:
                raise SystemExit(f'Bad checksum: {path}')
        _, _, tensors, _, offset = parse(path)
        for name, dims, dtype, start in tensors:
            if '_exps.weight' not in name:
                continue
            _, layer, key, _ = name.split('.')
            p = PARTS.index(key.split('_')[1])
            if dtype != 12 or dims != ([512,2048,256] if p == 2 else [2048,512,256]):
                raise SystemExit(f'Unexpected Q4_K tensor {name}')
            offsets[int(layer), p] = (path, offset + start)
    if len(offsets) != 120:
        raise SystemExit('Incomplete expert set')
    temp = None
    try:
        with direct(tempfile.NamedTemporaryFile(dir=DEST.parent, prefix='packing-', delete=False)) as out:
            temp = Path(out.name)
            out.write(MAGIC.ljust(HEADER, b'\0'))
            sha = hashlib.sha256()
            for layer in range(40):
                if layer % 5 == 0:
                    print(f'Packing layers {layer}–{layer+4}', flush=True)
                inputs = []
                try:
                    for p in range(3):
                        path, offset = offsets[layer, p]
                        file = direct(path.open('rb', buffering=0))
                        inputs.append(file)
                        file.seek(offset)
                    for _ in range(256):
                        block = b''.join(file.read(MATRIX) for file in inputs)
                        if len(block) != 3 * MATRIX:
                            raise OSError('Short read from Q4_K shard')
                        sha.update(block)
                        out.write(block)
                finally:
                    for file in inputs:
                        file.close()
            out.flush()
            os.fsync(out.fileno())
            if out.tell() != SIZE:
                raise OSError('Incomplete packed file')
            print('Verifying packed bytes', flush=True)
            out.seek(HEADER)
            if sha.hexdigest() != EXPECTED or digest(out) != EXPECTED:
                raise OSError('Packed data failed verification')
            out.seek(len(MAGIC))
            out.write(sha.hexdigest().encode('ascii'))
        os.link(temp, DEST)  # Publish only a complete cache. Never overwrite a concurrent build.
        print(DEST, SIZE, sha.hexdigest(), flush=True)
    finally:
        if temp:
            temp.unlink(missing_ok=True)


if __name__ == '__main__':
    pack()
