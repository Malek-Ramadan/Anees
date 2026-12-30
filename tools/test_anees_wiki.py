#!/usr/bin/env python3
"""Test the offline wiki workflow with synthetic code and chapters only."""
import json
from pathlib import Path
import plistlib
import runpy
import shutil
import subprocess
import sys
import tempfile
import unittest


class WikiTests(unittest.TestCase):
    def setUp(self):
        project = tempfile.TemporaryDirectory()
        self.addCleanup(project.cleanup)
        self.root = Path(project.name)
        self.wiki = self.root / "wiki"
        self.wiki.mkdir()
        self.script = self.root / "tools/anees_wiki.py"
        self.script.parent.mkdir()
        shutil.copyfile(Path(__file__).with_name(self.script.name), self.script)
        self.chapters = runpy.run_path(str(self.script))["CHAPTERS"]
        for page in self.chapters:
            self.write(f"wiki/{page}.md", f"# {page.title()}\n\n## About {page}\n\nExample for {page}.\n")
        (self.root / "native").mkdir()
        (self.root / "native/Info.plist").write_bytes(plistlib.dumps({
            "CFBundleShortVersionString": "7.1", "LSMinimumSystemVersion": "15.0"}))
        self.write("build-native.sh", "plutil -replace CFBundleShortVersionString -string 7.2")
        self.write("native/mac.mm", 'if (flag=="--check-example") {}')
        self.write("native/main.mm", 'if (a=="--test-option") {}')
        self.write("native/runtime.h",
                   'quantName(Quant q){return q==Quant::Q4?"Q4":q==Quant::IQ3?"IQ3":"IQ2";} Vocab=1024, MaxBatch=8;\n'
                   '"models/Muse-Glimmer-1.5-30B-IQ2_XS.gguf" "models/Muse-Glimmer-1.5-30B-Q4_K_M.gguf" '
                   '"models/Muse-Glimmer-1.5-30B-IQ3_S.gguf" gemmaFormat="QAT TEST";')
        self.write("native/chat.h", "unsigned ctx=4096;")
        self.write("native/reply.h", "unsigned defaultReasoning=128;")
        self.write("native/experts.h", "unsigned layers=12, routes=4;")
        self.write("native/reclaim.h", "target=2000000000, ceiling=3000000000;")
        self.write("native/attachments.h", "unsigned maxFiles=3;")
        self.write("native/memory-store.h", "// SOURCE_BODY_ONLY")
        self.write("server-api-key", "PRIVATE_FIXTURE")
        self.write("wiki/debug.log", "PRIVATE_FIXTURE")
        self.bundle = self.root / "resources/wiki.json"

    def write(self, file, text):
        (self.root / file).write_text(text, encoding="utf-8")

    def cli(self, *args, error=None):
        result = subprocess.run([sys.executable, "-I", self.script, *args], cwd=self.root,
                                capture_output=True, text=True, timeout=10)
        if error is None:
            self.assertEqual(result.returncode, 0, result.stderr)
        else:
            self.assertNotEqual(result.returncode, 0, args)
            self.assertIn(error, result.stderr)

    def test_check_and_update_generated_pages(self):
        self.cli("--check", error="--update")
        self.assertFalse((self.wiki / "review.json").exists())
        self.cli("--update")
        self.cli("--check")
        reference = (self.wiki / "reference.md").read_text(encoding="utf-8")
        for fact in ("7.2 defaults to `Q4`", "7.1 defaults to `IQ3`", "`IQ2` (2-bit)", "4,096", "12 layers",
                     "Muse Glimmer 1.5 30B with `Q4_K_M`, `IQ3_S` or `IQ2_XS`",
                     "Gemma 4 E4B with `QAT TEST`", "--check-example", "--test-option"):
            self.assertIn(fact, reference)
        self.write("wiki/reference.md", "stale")
        self.cli("--check", error="reference.md")
        self.assertEqual((self.wiki / "reference.md").read_bytes(), b"stale")
        self.cli("--update")
        self.assertEqual((self.wiki / "reference.md").read_text(encoding="utf-8"), reference)

    def test_check_model_specific_search_hints(self):
        self.write("native/anees-wiki.h", 'hint(@"glimmer", @"Retired article", muse);')
        self.cli("--update", error="Retired article")
        self.write("native/anees-wiki.h", 'hint(@"gemma", @"Retired article", gemma);')
        self.cli("--update", error="Retired article")
        self.write("native/anees-wiki.h", 'hint(@"glimmer", @"About engine", muse);')
        self.cli("--update")
        self.cli("--check")

    def test_voice_sources_and_shared_project_require_voice_review(self):
        project = "AneesVoice.xcodeproj"
        tracked = {
            "voice/Shared/Models/Choice.swift", "voice/iPad/App.entitlements",
            "voice/iPad/PrivacyInfo.xcprivacy", "voice/Package.swift", "voice/Package.resolved",
            "native/voice/mac-voice.h", "native/voice/CMakeLists.txt", "native/voice/bridge.mm",
            "voice-service/package.json", "voice-service/src/index.ts",
            f"{project}/project.pbxproj", f"{project}/xcshareddata/xcschemes/AneesVoiceKit.xcscheme",
        }
        ignored = {
            f"{project}/xcuserdata/user/Personal.xcscheme", "voice/.build/Deps.swift",
            "voice/DerivedData/Generated.swift", "voice/Output.app/Info.plist",
            "voice/weights.gguf", "voice/credentials/Local.plist", "voice/debug.log",
            "voice-service/.env", "voice-service/node_modules/example/package.json",
        }
        for path in tracked | ignored:
            (self.root / path).parent.mkdir(parents=True, exist_ok=True)
            self.write(path, "PRIVATE_FIXTURE")
        self.cli("--update")
        self.cli("--bundle", self.bundle)
        review = json.loads((self.wiki / "review.json").read_bytes())
        self.assertEqual(set(review["voice"]["sources"]), tracked)
        bundle = self.bundle.read_text(encoding="utf-8")
        self.assertNotIn("PRIVATE_FIXTURE", bundle)
        for path in ignored:
            self.assertNotIn(path, bundle)
        self.write("native/voice/mac-voice.h", "// changed")
        self.cli("--check", error="wiki/voice.md")
        self.write("wiki/voice.md", "# Voice\n\n## Opening the voice panel\n\nExample.\n")
        self.cli("--update")
        self.cli("--check")
        (self.root / project / "project.pbxproj").unlink()
        self.cli("--bundle", self.bundle, error="wiki/voice.md")

    def test_only_matching_chapter_unblocks_packaging(self):
        self.cli("--update")
        record = (self.wiki / "review.json").read_bytes()
        self.write("native/chat.h", "unsigned ctx=8192;")
        self.write("wiki/memory.md", "# Memory\n\n## Memory details\n\nUnrelated edit.\n")
        for args in [("--check",), ("--update",), ("--bundle", self.bundle)]:
            self.cli(*args, error="wiki/engine.md")
        self.assertFalse(self.bundle.exists())
        self.assertEqual((self.wiki / "review.json").read_bytes(), record)
        self.write("wiki/engine.md", "# Engine\n\n## Context\n\nAnees supports 8192 tokens.\n")
        self.cli("--bundle", self.bundle)
        self.cli("--check")
        data = self.bundle.read_bytes()
        rows = json.loads(data)
        self.assertEqual({row["slug"] for row in rows}, set(self.chapters) | {"reference"})
        self.assertTrue(any(r["slug"] == "engine" and "8192" in r["body"] for r in rows))
        self.assertTrue(any(r["slug"] == "reference" and "8,192" in r["body"] for r in rows))
        for excluded in (b"PRIVATE_FIXTURE", b"SOURCE_BODY_ONLY", b"server-api-key", b"debug.log"):
            self.assertNotIn(excluded, data)
        other = self.root / "second.json"
        self.cli("--bundle", other)
        self.assertEqual(other.read_bytes(), data)

    def test_code_only_review_requires_a_reason_and_expires(self):
        self.cli("--update")
        self.write("native/memory-store.h", "// formatting only")
        self.cli("--update", "--review", "memory", "--reason", "  ", error="--reason")
        reason = "Only the comment formatting changed."
        self.cli("--update", "--review", "memory", "--reason", reason)
        self.cli("--check")
        self.cli("--bundle", self.bundle)
        review = json.loads((self.wiki / "review.json").read_bytes())
        self.assertEqual(review["memory"]["review"], reason)
        self.assertNotIn(reason.encode(), self.bundle.read_bytes())
        self.write("native/memory-store.h", "void new_feature();")
        self.cli("--check", error="wiki/memory.md")


if __name__ == "__main__":
    unittest.main()
