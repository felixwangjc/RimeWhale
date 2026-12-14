"""Exercise a reset, a lost response, a repeated publish and a checksum mismatch."""
import io
import json
from contextlib import redirect_stdout
from pathlib import Path
import subprocess
import sys
import tempfile
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import github_release as releases

draft = {"assets": [], "draft": True, "html_url": "test", "tag_name": "v0.7.7"}
calls = []


def command(args, **kwargs):
    if args[1] == "api":
        assert args[-1] == "repos/example/test/releases/1"
        return json.dumps(draft)
    action = args[2]
    calls.append(action)
    if action == "list":
        return '[]' if 'create' not in calls else '[{"tagName":"v0.7.7"}]'
    if action == "view":
        return '{"databaseId":1}'
    if action == "upload":
        file = Path(args[4])
        if calls.count(action) == 1:
            raise subprocess.CalledProcessError(1, args)
        draft["assets"].append(dict(name=file.name, state="uploaded", size=file.stat().st_size,
                                    digest=releases.checksum(file), browser_download_url="untagged-test"))
        if calls.count(action) == 3:
            raise subprocess.CalledProcessError(1, args)
    if action == "edit":
        assert len(draft["assets"]) == 2
        draft["draft"] = False
        for asset in draft["assets"]:
            asset["browser_download_url"] = "published/" + asset["name"]
    return ""


with tempfile.TemporaryDirectory() as directory:
    files = [Path(directory) / name for name in ("lite.dmg", "full.dmg")]
    for file in files:
        file.write_text(file.name)
    args = ("git@github.com:example/test.git", "v0.7.7", files)
    with patch.object(releases.subprocess, "check_output", side_effect=command), patch("time.sleep"):
        log = io.StringIO()
        with redirect_stdout(log):
            releases.release(*args)
            releases.release(*args)
        assert "untagged-" not in log.getvalue() and "published/full.dmg" in log.getvalue()
        assert calls.count("upload") == 3 and calls.count("edit") == 1
        files[1].write_text("modified")
        try:
            releases.release(*args)
        except SystemExit as error:
            assert "full.dmg" in str(error)
        else:
            raise AssertionError("accepted a different file under the same release tag")
print("PASS: retries, checksums, idempotency and published URLs")
