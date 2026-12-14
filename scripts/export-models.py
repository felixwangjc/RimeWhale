"""Export the two standalone R2 objects, without invoking the app build or release."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import tempfile

root = Path(__file__).resolve().parents[1]
models = json.loads((root / "Resources/Models.json").read_text(encoding="utf-8"))
output = root / "build/r2-models"
bundles = [
    root / "build/RimeWhale.app/Contents/Resources",
    Path.home() / "Library/Input Methods/RimeWhale.app/Contents/Resources",
]
rime = Path(os.environ.get("RIME_DATA", Path.home() / "Library/Rime"))


def matches(path, spec):
    if path.is_symlink() or not path.is_file() or path.stat().st_size != spec["bytes"]:
        return False
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest() == spec["sha256"]


def export():
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as temp:
        stage = Path(temp)
        for model, spec in models.items():
            name = spec["file"]
            if matches(output / name, spec):
                print(f"Verified existing {name}")
                continue
            if model == "wanxiang":
                sources = [bundle / "Rime" / name for bundle in bundles] + [rime / name]
            elif model == "nova":
                sources = [bundle / name for bundle in bundles] + [root / "build/nova-v1/gpt2-lm.gguf"]
            else:
                raise ValueError(f"Unknown model: {model}")
            cache = Path.home() / "Library/Application Support/RimeWhale/Models"
            sources.insert(0, cache / spec["sha256"] / name)
            source = next((path for path in sources if matches(path, spec)), None)
            if not source:
                raise SystemExit(f"No verified local source for {name}")
            shutil.copyfile(source, stage / name)
            if not matches(stage / name, spec):
                raise SystemExit(f"Checksum mismatch after copying {name}")
        for path in stage.iterdir():
            path.replace(output / path.name)
    print(output)


if __name__ == "__main__":
    export()
