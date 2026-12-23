#!/usr/bin/env python3
"""Offline installer tests with tiny synthetic files. No weights or model runs."""
from contextlib import redirect_stderr, redirect_stdout
import hashlib
import io
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import anees_omni as omni


class OmniSetupTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name) / "models"
        self.data = b"GGUF-test-data"
        self.item = omni.Artifact("audio/test.gguf", len(self.data), hashlib.sha256(self.data).hexdigest())
        self.model = self.root / self.item.name
        self.part = omni.staging(self.model)

    def test_pinned_bundles(self):
        totals = {"Q4_K_M": 8872297088, "Q8_0": 12553460224, "both": 17580174624}
        for quant, total in totals.items():
            rows = omni.artifacts(quant)
            self.assertEqual(len(rows), 11 if quant == "both" else 10)
            self.assertEqual(len(set(item.name for item in rows)), len(rows))
            self.assertEqual(sum(item.size for item in rows), total)
            for item in rows:
                self.assertRegex(item.sha256, r"^[0-9a-f]{64}$")
                self.assertIn("/resolve/" + omni.REVISION + "/", item.url)
                self.assertTrue(item.url.startswith("https://huggingface.co/"))
                self.assertFalse(Path(item.name).is_absolute())
                self.assertNotIn("..", Path(item.name).parts)

    def test_no_network_or_files_by_default(self):
        with patch.object(omni, "fetch") as fetch, redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
            opts = ["--directory", str(self.root)]
            self.assertEqual(omni.main(opts), 0)
            self.assertEqual(omni.main(opts + ["--verify"]), 1)
            self.assertFalse(self.root.exists())
            fetch.assert_not_called()

    def test_resume_atomic_publish_and_recheck(self):
        self.part.parent.mkdir(parents=True)
        self.part.write_bytes(self.data[:4])
        self.assertEqual(omni.remaining(self.root, [self.item]), self.item.size - 4)

        def resume(item, part):
            self.assertEqual(item, self.item)
            self.assertFalse(self.model.exists())
            self.assertEqual(part.read_bytes(), self.data[:4])
            with part.open("ab") as dst:
                dst.write(self.data[4:])

        with patch.object(omni, "fetch", side_effect=resume) as fetch, redirect_stdout(io.StringIO()):
            omni.install(self.root, [self.item])
            self.assertFalse(self.part.exists())
            self.assertEqual(self.model.read_bytes(), self.data)
            self.assertEqual(omni.remaining(self.root, [self.item]), 0)
            omni.install(self.root, [self.item])
            fetch.assert_called_once()
            self.model.write_bytes(b"?" * self.item.size)
            with self.assertRaisesRegex(ValueError, "SHA-256"):
                omni.install(self.root, [self.item])
            self.assertEqual(self.model.read_bytes(), b"?" * self.item.size)

    def test_bad_staging_file_never_published(self):
        self.part.parent.mkdir(parents=True)
        self.part.write_bytes(b"X" * self.item.size)
        with patch.object(omni, "fetch") as fetch, self.assertRaisesRegex(ValueError, "SHA-256"):
            omni.install(self.root, [self.item])
        self.assertFalse(self.model.exists())
        fetch.assert_not_called()

    def test_reject_symlinks_and_unexpected_size(self):
        self.model.parent.mkdir(parents=True)
        self.model.write_bytes(self.data[:3])
        with self.assertRaisesRegex(ValueError, "byte count"):
            omni.install(self.root, [self.item])
        self.model.unlink()
        self.part.symlink_to(self.root / "elsewhere")
        with self.assertRaisesRegex(ValueError, "regular"):
            omni.install(self.root, [self.item])

    def test_low_free_space_fails_before_fetch(self):
        with patch.object(omni, "fetch") as fetch, patch.object(omni, "free_space", return_value=1):
            with self.assertRaisesRegex(ValueError, "Insufficient"):
                omni.install(self.root, [self.item])
            fetch.assert_not_called()

    def test_hardware_and_transport_flags(self):
        with patch.object(omni.platform, "system", return_value="Darwin"), \
                patch.object(omni.subprocess, "check_output", return_value="25769803776\nApple M4 Pro\n"):
            self.assertIn("half-duplex", omni.hardware())
        with patch.object(omni.subprocess, "run") as run:
            omni.fetch(self.item, self.part)
            args = run.call_args.args[0]
            self.assertEqual(args[args.index("--proto-redir") + 1], "=https")
            self.assertEqual(args[args.index("--continue-at") + 1], "-")
            self.assertEqual(args[args.index("--output") + 1], str(self.part))
            self.assertEqual(args[-1], self.item.url)


if __name__ == "__main__":
    unittest.main()
