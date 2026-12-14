"""Build a DMG with one self-contained Finder installer for the current user."""
import json
import sys
import plistlib
import subprocess
import tempfile
from pathlib import Path
import shutil

from push_version import publish

if sys.argv[1:] not in ([], ["--local-only"]):
    raise SystemExit("Usage: python3 scripts/package.py [--local-only]")

root = Path(__file__).resolve().parents[1]
app = root / "build/RimeWhale.app"
subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)
version = plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleShortVersionString"]
if version != plistlib.loads((root / "Resources/Info.plist").read_bytes())["CFBundleShortVersionString"]:
    raise SystemExit("Build the current version before packaging")
for path in app.rglob("*"):
    if path.suffix.lower() in {".dmg", ".pkg", ".zip", ".gram", ".gguf"} or path.name in {"Backups", "RimeWhale.app"}:
        raise SystemExit(f"Unexpected nested installer, model or backup: {path}")
arch = subprocess.check_output(["lipo", "-archs", app / "Contents/MacOS/RimeWhale"], text=True).strip().replace(" ", "-")
release = root / "build/release"
release.mkdir(parents=True, exist_ok=True)
specs = json.loads((app / "Contents/Resources/Models.json").read_text())
if specs != json.loads((root / "Resources/Models.json").read_text()) or set(specs) != {"wanxiang", "nova"}:
    raise SystemExit("Rebuild with the current model manifest")
subprocess.run([sys.executable, root / "scripts/export-models.py"], check=True)
targets = [release / f"RimeWhale-{version}-{arch}{suffix}.dmg" for suffix in ("", "-full")]
with tempfile.TemporaryDirectory(dir=release) as stage:
    volume = Path(stage) / "volume"
    installer = volume / "安装鲸输入法.app"
    bundle = installer / "Contents"
    executable = bundle / "MacOS" / "RimeWhaleInstaller"
    resources = bundle / "Resources"
    resources.mkdir(parents=True)
    executable.parent.mkdir()
    info = {
        "CFBundleIdentifier": "local.rimewhale.installer",
        "CFBundleIconFile": "RimeWhale.icns",
        "CFBundleName": "安装鲸输入法", "CFBundleExecutable": executable.name,
        "CFBundlePackageType": "APPL", "CFBundleShortVersionString": version,
        "CFBundleVersion": plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleVersion"],
        "LSMinimumSystemVersion": "13.0", "NSHighResolutionCapable": True,
    }
    (bundle / "Info.plist").write_bytes(plistlib.dumps(info))
    subprocess.run(["clang", "-fobjc-arc", "-O2", "-mmacosx-version-min=13.0",
                    "-framework", "Cocoa", str(root / "Resources/Installer.m"), "-o", str(executable)], check=True)
    shutil.copy2(root / "安装鲸输入法.command", resources / "install.sh")
    shutil.copy2(app / "Contents/Resources/RimeWhale.icns", resources / "RimeWhale.icns")
    subprocess.run(["ditto", "-c", "-k", "--keepParent", "--norsrc", "--zlibCompressionLevel", "0",
                    str(app), str(resources / "InputMethod.zip")], check=True)
    for full, target in enumerate(targets):
        draft = Path(stage) / target.name
        if full:
            models = resources / "OfflineModels"
            models.mkdir()
            for spec in specs.values():
                shutil.copyfile(root / "build/r2-models" / spec["file"], models / spec["file"])
        subprocess.run(["codesign", "--force", "--sign", "-", str(installer)], check=True)
        subprocess.run(["codesign", "--verify", "--deep", "--strict", str(installer)], check=True)
        label = "完整版" if full else "精简版"
        subprocess.run(["hdiutil", "create", "-srcfolder", str(volume), "-volname", f"鲸输入法 {version} {label}",
                        "-fs", "HFS+", "-format", "UDZO" if full else "ULMO", str(draft)], check=True)
        subprocess.run(["hdiutil", "verify", str(draft)], check=True)
    for target in targets:
        (Path(stage) / target.name).replace(target)
        print(target)
if "--local-only" not in sys.argv:
    publish(version, targets)
