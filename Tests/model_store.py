"""Run after --build-only and export-models.py. All writes use a disposable cache."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
app = root / "build/RimeWhale.app"
binary = app / "Contents/MacOS/RimeWhale"
specs = json.loads((app / "Contents/Resources/Models.json").read_text())
assert not any(p.suffix.lower() in (".gguf", ".gram") for p in app.rglob("*"))


def run(*args):
    subprocess.run([binary, *args], env=env, check=True)


with tempfile.TemporaryDirectory() as temp:
    stage = Path(temp)
    cache = stage / "cache"
    env = dict(os.environ, RIMEWHALE_MODEL_DIR=str(cache))
    legacy = stage / "legacy"
    (legacy / "Rime").mkdir(parents=True)
    run("--typing-test")
    assert not cache.exists()
    for key, spec in specs.items():
        name = spec["file"]
        old = (legacy / "Rime" if key == "wanxiang" else legacy) / name
        model = cache / spec["sha256"] / name
        # A same-size but wrong file must never be imported.
        with old.open("wb") as f:
            f.truncate(spec["bytes"])
        run("--migrate-models", legacy)
        assert not model.exists()
        shutil.copyfile(root / "build/r2-models" / name, old)
        run("--migrate-models", legacy)
        assert model.stat().st_size == spec["bytes"]
        before = model.stat()
        run("--migrate-models", legacy)
        run("--fetch-model", key)
        assert model.stat().st_ino == before.st_ino
        assert model.stat().st_mtime_ns == before.st_mtime_ns
        with model.open("r+b") as f:
            f.write(b"CORRUPT")
        run("--migrate-models", legacy)
        assert model.stat().st_ino != before.st_ino
        old.unlink()
    run("--offline-test")
    run("--typing-test")
    print("PASS: clean install, incompatible legacy model, migration, reuse and cache repair.")

# Start the real session before installing any model. Restrict each fixture
# to the files available in that particular installation.
for mode in ("wanxiang", "nova", "both"):
    with tempfile.TemporaryDirectory() as temp:
        stage = Path(temp)
        env = dict(os.environ, RIMEWHALE_MODEL_DIR=str(stage / "cache"), RIMEWHALE_TEST_REMOVE="1")
        legacy = stage / "legacy"
        (legacy / "Rime").mkdir(parents=True)
        for key, spec in specs.items():
            if mode in (key, "both"):
                folder = legacy / "Rime" if key == "wanxiang" else legacy
                shutil.copyfile(root / "build/r2-models" / spec["file"], folder / spec["file"])
        run("--test-offline-switch", mode, legacy)
        run("--typing-test")
        run("--self-test")
        if mode == "both":
            run("--install-models", root / "build/r2-models")
        print("PASS: cold start with", mode, flush=True)
