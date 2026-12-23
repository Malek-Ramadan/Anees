#!/usr/bin/env python3
"""Make a PLE-only GGUF (just per_layer_token_embd.weight) from a GGUF shard that contains it,
WITHOUT copying the ~11 GB table: the shard is cloned copy-on-write (APFS `cp -c`, no extra disk
space) and only the header of the clone is rewritten, so the table bytes stay where they are.

llama.cpp accepts such a file via --ple/--shard (it must hold exactly that one tensor).

usage: python3 make_ple_only.py <source shard .gguf> <output .gguf>
Standard library only.
"""
import os
import struct
import subprocess
import sys

TABLE = "per_layer_token_embd.weight"
# GGUF value types -> struct format (fixed-size scalars)
SCALAR = {0: "B", 1: "b", 2: "H", 3: "h", 4: "I", 5: "i", 6: "f", 7: "?", 10: "Q", 11: "q", 12: "d"}
STRING, ARRAY = 8, 9


class Reader:
    def __init__(self, f):
        self.f = f

    def read(self, fmt):
        n = struct.calcsize("<" + fmt)
        return struct.unpack("<" + fmt, self.f.read(n))[0]

    def string(self):
        return self.f.read(self.read("Q")).decode("utf-8")

    def value(self, t):
        if t in SCALAR:
            return self.read(SCALAR[t])
        if t == STRING:
            return self.string()
        if t == ARRAY:
            et, n = self.read("I"), self.read("Q")
            if et in SCALAR:  # skip fixed-size arrays quickly
                self.f.seek(n * struct.calcsize("<" + SCALAR[et]), os.SEEK_CUR)
                return None
            return [self.value(et) for _ in range(n)]
        raise ValueError(f"unknown GGUF value type {t}")


def parse(path):
    with open(path, "rb") as f:
        r = Reader(f)
        if f.read(4) != b"GGUF":
            raise SystemExit(f"{path}: not a GGUF file")
        version, n_tensors, n_kv = r.read("I"), r.read("Q"), r.read("Q")
        kv = {}
        for _ in range(n_kv):
            key, t = r.string(), r.read("I")
            kv[key] = (t, r.value(t))
        tensors = []
        for _ in range(n_tensors):
            name = r.string()
            nd = r.read("I")
            dims = [r.read("Q") for _ in range(nd)]
            tensors.append((name, dims, r.read("I"), r.read("Q")))
        align = kv.get("general.alignment", (4, 32))[1]
        pos = f.tell()
        data_start = (pos + align - 1) // align * align
    return version, kv, tensors, align, data_start


def s(x):
    b = x.encode("utf-8")
    return struct.pack("<Q", len(b)) + b


def build_header(version, kvs, tensor, pad_len):
    out = b"GGUF" + struct.pack("<IQQ", version, 1, len(kvs) + 1)
    for key, t, v in kvs:
        out += s(key) + struct.pack("<I", t) + (s(v) if t == STRING else struct.pack("<" + SCALAR[t], v))
    out += s("ple_only.padding") + struct.pack("<I", STRING) + s(" " * pad_len)
    name, dims, ttype, off = tensor
    out += s(name) + struct.pack("<I", len(dims)) + b"".join(struct.pack("<Q", d) for d in dims)
    out += struct.pack("<IQ", ttype, off)
    return out


def main():
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    src, dst = sys.argv[1], sys.argv[2]
    version, kv, tensors, align, data_start = parse(src)
    table = [t for t in tensors if t[0] == TABLE]
    if not table:
        raise SystemExit(f"{src} does not contain {TABLE}")
    if os.path.exists(dst):
        raise SystemExit(f"{dst} exists, refusing to overwrite")

    # ggml's GGUF reader requires the first tensor at data offset 0, so the new data section must
    # start exactly where the table starts: the header absorbs everything before it (a padding
    # string; GGUF strings may be up to 1 GiB). Only the header region is rewritten.
    name, dims, ttype, off = table[0]
    new_start = data_start + off
    if new_start % align:
        raise SystemExit("table is not aligned")
    tensor = (name, dims, ttype, 0)
    kvs = [("general.alignment", 4, align)]
    if "general.architecture" in kv:
        kvs.append(("general.architecture", STRING, kv["general.architecture"][1]))
    base = len(build_header(version, kvs, tensor, 0))
    pad = new_start - base
    if pad < 0 or pad > 1024**3:
        raise SystemExit(f"cannot pad the header to {new_start} bytes")
    header = build_header(version, kvs, tensor, pad)
    assert len(header) == new_start, (len(header), new_start)

    subprocess.run(["cp", "-c", src, dst], check=True)  # APFS clone: shares all data blocks
    with open(dst, "r+b") as f:
        f.write(header)  # only the header blocks get new storage

    v2, kv2, t2, a2, ds2 = parse(dst)
    assert [t[0] for t in t2] == [TABLE] and ds2 == new_start and t2[0] == tensor
    print(f"wrote {dst}: 1 tensor {name} dims={dims} type={ttype} at file offset {new_start} "
          f"(header incl. padding); table bytes shared copy-on-write with {src}")


if __name__ == "__main__":
    main()
