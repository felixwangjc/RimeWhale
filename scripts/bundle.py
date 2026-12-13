"""Package the source identifier, localized names and a monochrome menu icon."""
import hashlib
import json
import plistlib
import sys
from pathlib import Path

bundle = Path(sys.argv[1])
resources = bundle / "Resources"
fixtures = Path(__file__).resolve().parents[1] / "评测数据" / "acceptance-offline.jsonl"
frozen = fixtures.read_bytes()
if hashlib.sha256(frozen).hexdigest() != "ff85d139ade73c87254e30e431e36b4f479f8fcbd1eca25ec86642070367c3da":
    raise ValueError("Unexpected public benchmark fixture")
fields = ("id", "split", "group", "category", "scoring", "pinyin", "model_context", "base", "candidates", "target")
cases = [{k: row[k] for k in fields} for row in map(json.loads, frozen.splitlines())]
(resources / "public-acceptance.json").write_text(json.dumps(cases, ensure_ascii=False))
path = bundle / "Info.plist"
info = plistlib.loads(path.read_bytes())
source_id = info["CFBundleIdentifier"] + ".Bilingual"
info["ComponentInputModeDict"] = {
    "tsInputModeListKey": {source_id: {
        "TISInputSourceID": source_id, "TISIntendedLanguage": "zh-Hans",
        "tsInputModeDefaultStateKey": True, "tsInputModeIsVisibleKey": True,
        "tsInputModeScriptKey": "smUnicodeScript",
        "tsInputModeCharacterRepertoireKey": ["Hans", "Hant", "Latn"],
        "tsInputModePrimaryInScriptKey": True,
        "tsInputModeMenuIconFileKey": "Whale.pdf",
        "tsInputModePaletteIconFileKey": "Whale.pdf",
    }},
    "tsVisibleInputModeOrderedArrayKey": [source_id],
}
path.write_bytes(plistlib.dumps(info))
for lang, title in [("en", "RimeWhale"), ("zh-Hans", "鲸输入法"), ("zh-Hant", "鯨輸入法")]:
    directory = resources / (lang + ".lproj")
    directory.mkdir(exist_ok=True)
    names = ("CFBundleName", "CFBundleDisplayName", info["CFBundleIdentifier"], source_id)
    (directory / "InfoPlist.strings").write_text(
        "".join(f'"{key}" = "{title}";\n' for key in names), encoding="utf-8")
# A vector whale silhouette in a 16-point PDF menu icon.
stream = b"0 g 1 9 m 3 8 4 8 5 8 c 8 14 15 12 15 8 c 15 2 6 1 3 6 c 2 5 1 5 0 5 c 1 6 1 8 1 9 c f 1 g 12 8 1 1 re f"
objects = [b"<< /Type /Catalog /Pages 2 0 R >>", b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
           b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 16 16] /Resources << >> /Contents 4 0 R >>",
           b"<< /Length %d >>\nstream\n" % len(stream) + stream + b"\nendstream"]
pdf = bytearray(b"%PDF-1.4\n")
offsets = []
for i, obj in enumerate(objects, 1):
    offsets.append(len(pdf))
    pdf.extend(b"%d 0 obj\n" % i + obj + b"\nendobj\n")
xref = len(pdf)
pdf.extend(b"xref\n0 5\n0000000000 65535 f \n")
for offset in offsets:
    pdf.extend(b"%010d 00000 n \n" % offset)
pdf.extend(b"trailer << /Size 5 /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % xref)
(resources / "Whale.pdf").write_bytes(pdf)
