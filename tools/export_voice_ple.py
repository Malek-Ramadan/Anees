#!/usr/bin/env python3
"""Export the compact Engram prefix without altering any model file."""

import argparse
import hashlib
import os
from pathlib import Path
import shutil
import tempfile
import unittest

TABLE_START = 302_031_424
TABLE_BYTES = 72 * 160_003_584
PREFIX_BYTES = TABLE_START + TABLE_BYTES
SOURCE_BYTES = 27_989_660_224
CHECKSUM = "c3ff295ff465e4854c8ae1027f2003fbe4dc840bd3f79dd0d7a99f1cace11a6f"


def export_prefix(source, destination, length, reference=None, table_start=0):
    """Publish only verified complete bytes. Link refuses an existing name."""
    source, destination = Path(source), Path(destination)
    if destination.exists() or destination.is_symlink():
        raise FileExistsError(destination)
    if shutil.disk_usage(destination.parent).free < length + 5 * 1024**3 and reference is not None:
        raise OSError("Insufficient destination space including a 5 GiB reserve.")
    temporary = None
    digest = hashlib.sha256()
    try:
        with source.open("rb") as reader, tempfile.NamedTemporaryFile(
                mode="wb", dir=destination.parent, prefix=".ple-export-", delete=False) as output:
            temporary = Path(output.name)
            offset = 0
            while offset < length:
                # Split at the table boundary so reference comparison starts exactly there.
                count = min(1024 * 1024, length - offset)
                if offset < table_start:
                    count = min(count, table_start - offset)
                chunk = reader.read(count)
                if len(chunk) != count:
                    raise OSError("Source ended before the required prefix.")
                if reference is not None and offset >= table_start:
                    if reference.read(count) != chunk:
                        raise ValueError("Engram table differs from the original shard.")
                output.write(chunk)
                digest.update(chunk)
                offset += count
            output.flush()
            os.fsync(output.fileno())
        os.link(temporary, destination)
        return digest.hexdigest()
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


def export_model(source, shard, destination):
    if source.stat().st_size != SOURCE_BYTES or shard.stat().st_size != SOURCE_BYTES:
        raise ValueError("Expected the exact full-size PLE clone and original Q4 shard.")
    with source.open("rb") as reader:
        reader.seek(TABLE_START - 96)
        if hashlib.sha256(reader.read(96)).hexdigest() != CHECKSUM:
            raise ValueError("Unexpected PLE table header.")
    with shard.open("rb") as reference:
        reference.seek(TABLE_START)
        return export_prefix(source, destination, PREFIX_BYTES, reference, TABLE_START)


class PrefixTests(unittest.TestCase):
    def test_exact_and_no_overwrite(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "source"
            source.write_bytes(b"header" + b"table" + b"unused")
            dest = root / "compact"
            expected = b"headertable"
            self.assertEqual(export_prefix(source, dest, len(expected)), hashlib.sha256(expected).hexdigest())
            self.assertEqual(dest.read_bytes(), expected)
            with self.assertRaises(FileExistsError):
                export_prefix(source, dest, 3)
            self.assertEqual(dest.read_bytes(), expected)
            with self.assertRaises(OSError):
                export_prefix(source, root / "short", 1000)
            self.assertFalse((root / "short").exists())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--test", action="store_true")
    args = parser.parse_args()
    if args.test:
        suite = unittest.defaultTestLoader.loadTestsFromTestCase(PrefixTests)
        return 0 if unittest.TextTestRunner().run(suite).wasSuccessful() else 1
    if args.output is None:
        parser.error("Specify a new output filename.")
    root = Path(__file__).resolve().parents[1] / "models"
    source = root / "ple-iq4nl-from-ggml-org.gguf"
    shard = root / "Qwen4-35B-A3B-Q4_K_M-00002-of-00003.gguf"
    digest = export_model(source, shard, args.output)
    print(f"{PREFIX_BYTES} bytes, SHA-256 {digest}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
