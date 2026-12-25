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

# Include enum raw values and toolbar labels that are passed indirectly to tr().
literal_labels = {"简体中文", "语言 / Language", "截图 图片 screenshot image",
                  "剪贴板图片 clipboard image", "文本 text"}
for source in (root / "PinKit").glob("*.swift"):
    code = source.read_text()
    keys = set(re.findall(r'\btr\(\s*"([^"]+)"', code))
    keys.update(re.findall(r'"([^"\n]*[一-鿿][^"\n]*)"', code))
    for key in sorted(keys - literal_labels - translations.keys()):
        errors.append(f"{source.name}: missing English translation for {key}")

if errors:
    raise SystemExit("\n".join(errors))
print(f"Documentation links and {len(translations)} translations checked.")
