#!/usr/bin/env python3
"""VoiceMode's help is our own page: check it, stdlib only.

    scripts/fm/help-check.py [REPO]     exit 0 when every check holds, else 1

- Assets/Help holds one file, en/help.html: the app falls back to it from any
  language (HelpViewController), and no Delta Chat help ships.
- "Delta Chat" appears once, in the credit "based on Delta Chat".
- Every anchor the app opens Help at (a `fragment: "#..."` in the Swift code)
  has an `id` in the page, and so do the sections we promise: backup and a
  second device.
"""
import re
import sys
from pathlib import Path

repo = Path(sys.argv[1] if len(sys.argv) > 1 else Path(__file__).resolve().parents[2])
help_dir = repo / "deltachat-ios" / "Assets" / "Help"
page = help_dir / "en" / "help.html"
bad = []

files = sorted(str(p.relative_to(help_dir)) for p in help_dir.rglob("*") if p.is_file())
if files != ["en/help.html"]:
    bad.append(f"Assets/Help holds {len(files)} files, not en/help.html alone: {files[:6]}")

text = page.read_text(encoding="utf-8") if page.is_file() else ""
names = len(re.findall(r"Delta\s+Chat", text))
if names != 1 or "based on Delta Chat" not in text:
    bad.append(f'"Delta Chat" appears {names} times; want once, in "based on Delta Chat"')

ids = set(re.findall(r'\bid="([^"]+)"', text))
linked = set()
for swift in (repo / "deltachat-ios").rglob("*.swift"):
    linked |= set(re.findall(r'fragment:\s*"#([^"]+)"', swift.read_text(encoding="utf-8", errors="replace")))
if not linked:
    bad.append("no fragment: \"#...\" found in the Swift code: the search is broken")
for anchor in sorted(linked | {"backup", "multiclient"}):
    if anchor not in ids:
        bad.append(f"no id=\"{anchor}\" in the page")

for line in bad:
    print(f"help-check: {line}")
print(f"help-check: {'FAIL' if bad else 'ok'}: {len(files)} file(s), anchors linked {sorted(linked)}")
sys.exit(1 if bad else 0)
