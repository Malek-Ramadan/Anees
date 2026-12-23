# Anees development

Keep the offline wiki current in the same change as the code. Read `wiki/maintenance.md` and use the source map in `wiki/reference.md` to locate the primary chapter. Also update any other affected chapters, examples, limits and privacy descriptions. Use the implementation as the source of truth. Keep chat-retrievable sections short and give each a unique heading. Never put secrets, logs or user conversations into the wiki.

Run `python3 tools/anees_wiki.py --update`, then `python3 tools/anees_wiki.py --check` and `python3 tools/test_anees_wiki.py`. Include the generated index, reference and review record. For a reviewed code-only change with no documentation impact, record a specific reason using the procedure in the maintenance chapter. Do not reset or hand-edit the review record to silence a check.

Rebuild affected apps with `./build-native.sh --q4` and/or `./build-native.sh`, and run each rebuilt executable with `--check-wiki`. Run `--check-wiki-live`, `--check-memory` and `--check-history` for changes to self-question routing or prompt construction. Preserve the bundle IDs, original data locations and compatibility with saved conversations.
