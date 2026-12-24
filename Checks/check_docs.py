"""Verify the links and localized copy shipped with PinKit on macOS."""

import json
import re
import subprocess
from pathlib import Path

root = Path(__file__).resolve().parents[1]
errors = []
external = {}
for doc in root.glob("*.md"):
    content = doc.read_text()
    links = re.findall(r"\]\(([^)]+)\)", content)
    links += re.findall(r'(?:src|href)="([^"]+)"', content)
    external[doc.name] = {link for link in links if link.startswith("https://github.com/")}
    for link in links:
        if "://" not in link and not (doc.parent / link.split("#")[0]).exists():
            errors.append(f"{doc.name}: broken link {link}")

for link in external["README.md"] ^ external["README.en.md"]:
    errors.append(f"GitHub link missing from one README: {link}")

catalog = root / "PinKit/en.lproj/Localizable.strings"
translations = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", catalog]))
for key, text in translations.items():
    if not text.strip() or re.findall(r"%[@d]", key) != re.findall(r"%[@d]", text):
        errors.append(f"{catalog.name}: check translation and placeholders for {key}")

for source in (root / "PinKit").glob("*.swift"):
    for key in re.findall(r'\btr\(\s*"([^"]+)"', source.read_text()):
        if key not in translations:
            errors.append(f"{source.name}: missing English translation for {key}")

if errors:
    raise SystemExit("\n".join(errors))
print(f"Documentation links and {len(translations)} translations checked.")
