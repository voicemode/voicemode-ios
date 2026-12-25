#!/usr/bin/env python3
"""fm: no string of the app names Delta Chat or links to its download page.

Usage: scripts/fm/names-check.py        run from the repo root
Reads every deltachat-ios/*.lproj/Localizable.strings, and InfoPlist.strings, the
questions iOS asks for us (camera, photos, location). No key is let off.
Exit: 0 none found, 1 found (each printed), 2 no strings file read.
"""
import glob
import re
import sys

# the name as the 50 translations write it: spaced, joined, hyphened, and in their own letters
NAME = re.compile(r"\bdelta\b|delta[ \u00a0-]?chat|дельта|get\.delta\.chat|دلتا ?چت|ဒယ်လ်တာချတ်|دێڵتا ?چات|델타 ?채팅|דלתא", re.IGNORECASE)

files = sorted(p for name in ("Localizable", "InfoPlist") for p in glob.glob(f"deltachat-ios/*.lproj/{name}.strings"))
bad = 0
for path in files:
    with open(path, encoding="utf-8") as lines:
        for number, line in enumerate(lines, 1):
            entry = re.match(r'"?([^"\s]+)"? = "(.*)";', line)
            if entry and NAME.search(entry[2]):
                bad += 1
                print(f"{path}:{number}: {entry[1]}: {entry[2][:120]}")
if not files:
    sys.exit("names-check: no strings files under deltachat-ios: run it from the repo root")
print(f"names-check: {len(files)} files, {bad} strings name Delta Chat")
sys.exit(1 if bad else 0)
