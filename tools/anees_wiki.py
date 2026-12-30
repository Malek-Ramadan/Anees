#!/usr/bin/env python3
"""Build the Mac apps' offline wiki. Only the Markdown chapters enter the bundle."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import tempfile

ROOT = Path(__file__).resolve().parents[1]
WIKI = ROOT / "wiki"
STATE = WIKI / "review.json"
CHAPTERS = ("overview", "guide", "engine", "memory", "inputs", "voice", "development",
            "integrations", "maintenance")
# Each first-party file has one primary review chapter. The generated index lists
# the actual assignments, including newly created files.
OWNERS = (
    ("voice", r"(?:voice|voice-service|native/voice|AneesVoice\.xcodeproj)/|native/(speak|build-voice)\.|download-voice\."),
    ("maintenance", r"(native/.*wiki|tools/.*wiki)"),
    ("engine", r"native/test-memory\.py$"),
    ("overview", r"native/mac\.mm$"),
    ("memory", r"native/(test-)?(chat-)?(memory|history|private-db)"),
    ("inputs", r"(native/(test-)?(attachment|file-export|export|speech|vision|web|build-speech)|download-(vision|speech))"),
    ("guide", r"native/(test-)?(markdown|transcript|reply|model-panel|models)"),
    ("integrations", r"native/(test-)?openai-server\.(h|mm)$"),
    ("engine", r"native/.*\.(metal|h)$|native/(test-(context|experts|gdn|iq2|loading|paged|q4|resume|ring|tokenizer)|pack-q4|layout)"),
    ("integrations", r"mcp/|native/main\.mm$|(?:server|chat|use-local-model|qwen-|tools/print-api-key)"),
)
EXTENSIONS = {".h", ".mm", ".metal", ".cpp", ".c", ".m", ".swift", ".plist", ".py",
              ".sh", ".patch", ".cmake", ".command", ".hpp", ".cc", ".inc",
              ".pbxproj", ".xcscheme", ".xctestplan", ".xcconfig", ".entitlements",
              ".xcprivacy", ".xcstrings", ".modulemap", ".js", ".ts", ".mjs"}
BUILD_FILES = {"CMakeLists.txt", "CMakePresets.json", "Package.resolved", "contents.xcworkspacedata",
               "package.json", "package-lock.json", "tsconfig.json", "pyproject.toml", "requirements.txt"}
SKIP_DIRS = {"__pycache__", "xcuserdata", "deriveddata", "build", "build-voice", "dist", "vendor",
             "node_modules", "pods", "sourcepackages", "third_party", "secrets", "credentials", "logs"}

def sources():
    groups = {name: {} for name in CHAPTERS}
    paths = list(ROOT.glob("*.sh"))
    paths.extend((ROOT / "mcp").glob("*.md"))
    for folder in ("native", "mcp", "tools", "voice", "voice-service", "AneesVoice.xcodeproj"):
        for directory, dirs, files in os.walk(ROOT / folder):
            dirs[:] = [d for d in dirs if d.lower() not in SKIP_DIRS and not d.startswith(".")
                       and not d.endswith((".app", ".framework", ".xcframework", ".xcresult"))]
            for name in files:
                path = Path(directory) / name
                if name.startswith(".") or path.is_symlink():
                    continue
                if name in BUILD_FILES or path.suffix in EXTENSIONS:
                    paths.append(path)
    for path in sorted(paths):
        key = path.relative_to(ROOT).as_posix()
        owner = next((page for page, pattern in OWNERS if re.match(pattern, key)), "development")
        groups[owner][key] = digest(path.read_bytes())
    return groups

def digest(data):
    return hashlib.sha256(data).hexdigest()

def read(path):
    return (ROOT / path).read_text(encoding="utf-8")

def reference(groups):
    def value(file, pattern):
        m = re.search(pattern, read(file))
        if not m:
            raise ValueError(f"Update the wiki extractor for {file} ({pattern})")
        return m.group(1)

    def num(file, name):
        return int(value("native/" + file, rf"\b{name}\s*=\s*(\d+)"))

    info = plistlib.loads((ROOT / "native/Info.plist").read_bytes())
    q4 = value("build-native.sh", r'CFBundleShortVersionString -string ([\d.]+)')
    checks = sorted(set(re.findall(r'"(--check-[\w-]+)"', read("native/mac.mm"))))
    flags = sorted(set(re.findall(r'a=="(--[\w-]+)"', read("native/main.mm"))))
    quants = re.findall(r'"([^"]+)"', value("native/runtime.h", r'quantName\(Quant q\)\{([^}]+)\}'))
    muse = sorted(set(re.findall(r'Muse-Glimmer-1\.5-30B-(\w+)\.gguf', read("native/runtime.h"))), reverse=True)
    gemma = value("native/runtime.h", r'gemmaFormat\s*=\s*"([^"]+)"')
    if len(quants) != 3 or len(muse) != 3:
        raise ValueError("Update the wiki for the available model builds.")
    lines = ["# Build reference", "", "## Versions and model limits", "",
        f"The default model in both apps is Qwen4-35B-A3B. Anees.app {q4} defaults to `{quants[0]}`. Anees IQ3.app {info['CFBundleShortVersionString']} defaults to `{quants[1]}`. "
        f"Qwen4 also supports `{quants[2]}` (2-bit). In Model Settings, either app can switch to Muse Glimmer 1.5 30B with `{muse[0]}`, `{muse[1]}` or `{muse[2]}`, or to Gemma 4 E4B with `{gemma}`. "
        f"All three models offer Hybrid, Core in RAM and Full model in RAM, subject to available files and memory. Both apps require macOS {info['LSMinimumSystemVersion']} or later.",
        "",
        f"- The native session defaults to {num('chat.h', 'ctx'):,} tokens. Think defaults to {num('reply.h','defaultReasoning'):,} reasoning tokens.",
        f"- Qwen4 has {num('experts.h','layers')} layers, {num('experts.h','routes')} routed experts per token per layer, "
        f"{num('runtime.h','Vocab'):,} vocabulary entries and a maximum batch of {num('runtime.h','MaxBatch')} tokens.",
        f"- Qwen4’s 4-bit Hybrid adaptive buffer budget targets {num('reclaim.h','target') / 1e9:g} GB and has a ceiling of "
        f"{num('reclaim.h','ceiling') / 1e9:g} GB. This only covers model buffers.",
        "- Muse Glimmer runs its dense network in llama.cpp without an expert cache.",
        "- Gemma 4 E4B also runs in llama.cpp, with a draft head and a vision projector for Voice.",
        f"- A message accepts up to {num('attachments.h','maxFiles')} files.",
        "", "## App diagnostics", "",
        "Invoke one flag at a time on the executable inside the app bundle. The live web test makes network requests. "
        "Some checks require the local models or extra fixtures.", "",
        ", ".join(f"`{flag}`" for flag in checks) + ".",
        "", "## Command line flags", "",
        "The native terminal executable accepts the following long options. Run `./qwen-4bit.sh --help` for argument syntax.", "",
        ", ".join(f"`{flag}`" for flag in flags) + "."]
    for page, files in groups.items():
        lines += ["", f"## Source files for {page}", "",
                  f"Review `wiki/{page}.md` when these files change.", ""]
        lines.extend(f"- `{path}`" for path in sorted(files))
    return "\n".join(lines) + "\n"

def sections(page, text):
    head, *parts = re.split(r"^## ", text, flags=re.M)
    if not re.fullmatch(r"# [^\n]+", head.strip()) or not parts:
        raise ValueError(f"{page}.md needs a page heading followed by ## sections.")
    for part in parts:
        title, _, body = part.partition("\n")
        if not body.strip() or not 0 < len(title.strip()) <= 120 or body.count('```') % 2:
            raise ValueError(f"Empty or malformed section in {page}.md ({title})")
        yield dict(slug=page, page=head.strip()[2:], title=title.strip(), body=body.strip())

def save(path, data, check):
    data = data.encode("utf-8")
    if path.exists() and path.read_bytes() == data:
        return
    if check:
        raise ValueError(f"{path.name} needs refreshing. Run python3 tools/anees_wiki.py --update")
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as stream:
        stream.write(data)
        os.fchmod(stream.fileno(), 0o644)
    os.replace(stream.name, path)

def build(args):
    groups = sources()
    previous = json.loads(STATE.read_text(encoding="utf-8")) if STATE.exists() else {}
    if not previous and not args.update:
        raise ValueError("No wiki review record. Review the chapters and run --update.")
    pages = {page: read(f"wiki/{page}.md") for page in CHAPTERS}
    extra = {p.stem for p in WIKI.glob("*.md")} - set(pages) - {"README", "reference"}
    if extra:
        raise ValueError(f"Add new wiki pages to CHAPTERS first: {sorted(extra)}")
    reviewed, stale = {}, []
    for page, files in groups.items():
        old = previous.get(page, {})
        prior = old.get("sources", {})
        changes = sorted(p for p in files.keys() | prior.keys() if files.get(p) != prior.get(p))
        chapter = digest(pages[page].encode())
        row = dict(chapter=chapter, sources=files)
        if changes and chapter == old.get("chapter"):
            if page not in args.review:
                stale.append(f"wiki/{page}.md ← " + ", ".join(changes))
            else:
                row["review"] = args.reason.strip()
        elif chapter == old.get("chapter") and "review" in old:
            row["review"] = old["review"]
        reviewed[page] = row
    if stale:
        raise ValueError("Code changed. Update the affected wiki chapters before packaging.\n" +
            "\n".join(stale) + "\nFor changes with no documentation impact, review the diff and use "
            "--update --review CHAPTER --reason \"why the text is still accurate\".")
    pages["reference"] = reference(groups)
    rows, names = [], set()
    index = ["# Anees Wiki", "",
        "Open **Help → Anees Wiki** in either Mac app to search these chapters offline. "
        "Ask “How do you work?” in chat or type `/wiki` followed by a topic.", ""]
    for page, text in pages.items():
        entries = list(sections(page, text))
        index.append(f"- [{entries[0]['page']}]({page}.md) · {len(entries)} topics")
        for item in entries:
            title = item["title"].casefold()
            if title in names:
                raise ValueError(f"Duplicate wiki heading: {title}")
            names.add(title)
        rows.extend(entries)
    lookup = ROOT / "native/anees-wiki.h"
    if lookup.exists():
        for title in re.findall(r'^\s*hint\(.*?, @"([^"]+)"(?:, \w+)?\);', read(lookup), re.M):
            if title.casefold() not in names:
                raise ValueError(f"Update the wiki lookup for renamed heading: {title}")
    index += ["", "## Maintaining the wiki", "",
        "Edit the relevant Markdown chapter with each code change. See the [maintenance workflow](maintenance.md) "
        "and [source map](reference.md). This index and the build reference are generated.", "",
        "Historical results and longer reproduction notes are in the [4-bit](../QWEN4-4BIT.md), "
        "[IQ3](../QWEN4-NATIVE.md) and [alternate M4](../QWEN4-M4.md) guides.", ""]
    save(WIKI / "reference.md", pages["reference"], args.check)
    save(WIKI / "README.md", "\n".join(index), args.check)
    save(STATE, json.dumps(reviewed, indent=2, ensure_ascii=False, sort_keys=True) + "\n", args.check)
    if args.bundle:
        save(args.bundle, json.dumps(rows, ensure_ascii=False, separators=(",", ":")) + "\n", False)
    print(f"Anees Wiki · {len(pages)} chapters · {len(rows)} topics · {sum(map(len,groups.values()))} tracked files")

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("--check", action="store_true", help="Verify without writing")
    action.add_argument("--update", action="store_true", help="Refresh index, reference and review record")
    action.add_argument("--bundle", type=Path, help="Refresh and package the reviewed chapters as JSON")
    parser.add_argument("--review", choices=CHAPTERS, action="append", default=[])
    parser.add_argument("--reason", help="Document why a reviewed change needs no prose edits")
    args = parser.parse_args()
    if args.review and (not args.update or not (args.reason or "").strip()):
        parser.error("--review requires --update and a nonempty --reason")
    try:
        build(args)
    except (OSError, ValueError) as exc:
        parser.error(str(exc))

if __name__ == "__main__":
    main()
