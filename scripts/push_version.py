"""Publish the current source version after DMG verification, only in opted-in checkouts."""
import os
import plistlib
import re
import subprocess
from pathlib import Path
from github_release import release

ROOT = Path(__file__).resolve().parents[1]
PROJECT = [
    ".gitignore", "*.md", "*.command", "Sources", "Resources", "Tests",
    "Vendor", "scripts", "评测数据",
]


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, text=True).strip()


def publish(version, files):
    if not (ROOT / ".git").exists():
        return
    configured = subprocess.run(
        ["git", "config", "--local", "--get", "rimewhale.autoPushRemote"],
        cwd=ROOT, capture_output=True, text=True, check=False,
    )
    if configured.returncode == 1:
        return
    configured.check_returncode()
    expected = configured.stdout.strip()
    if not expected or git("remote", "get-url", "--push", "--all", "origin") != expected:
        raise SystemExit("origin 推送地址与本机授权的地址不符，已停止推送。")
    if git("branch", "--show-current") != "main":
        raise SystemExit("仅 main 分支自动发布。")
    if not re.fullmatch(r"\d+\.\d+\.\d+", version):
        raise SystemExit("无效的版本号")
    if len(files) != 2 or not all(f.is_file() and f.stat().st_size for f in files):
        raise SystemExit("请先构建精简版和完整版 DMG。")
    tag = f"v{version}"
    if git("tag", "--list", tag):
        if git("rev-parse", f"{tag}^{{commit}}") != git("rev-parse", "HEAD"):
            print(f"{tag} 已存在，本次重打包跳过发布。")
            return
        if git("status", "--porcelain", "--", *PROJECT):
            raise SystemExit("已有标签的版本包含未提交的修改，请先更新版本号。")
    else:
        if git("diff", "--cached", "--name-only"):
            raise SystemExit("已有手动暂存的修改，请先提交，再重试发布。")
        versions = git("tag", "--list", "v*").splitlines()
        for existing in versions:
            if re.fullmatch(r"v\d+\.\d+\.\d+", existing):
                if tuple(map(int, version.split("."))) <= tuple(map(int, existing[1:].split("."))):
                    raise SystemExit(f"当前版本未高于已有版本 {existing}。")
        git("add", "-A", "--", *PROJECT)
        if git("diff", "--cached", "--name-only"):
            git("commit", "-m", f"Release RimeWhale {tag}")
        git("tag", tag)
    # A network failure leaves the tag intact. Retry the same commit without moving it.
    subprocess.run(
        ["git", "push", "--atomic", "--set-upstream", "origin", "main", f"refs/tags/{tag}"],
        cwd=ROOT, check=True, env={**os.environ, "GIT_TERMINAL_PROMPT": "0"},
    )
    print(f"已推送 main 和 {tag}", flush=True)
    release(expected, tag, files)


if __name__ == "__main__":
    info = plistlib.loads((ROOT / "Resources/Info.plist").read_bytes())
    version = info["CFBundleShortVersionString"]
    output = ROOT / "build/release"
    executable = ROOT / "build/RimeWhale.app/Contents/MacOS/RimeWhale"
    arch = subprocess.check_output(["lipo", "-archs", executable], text=True).strip().replace(" ", "-")
    publish(version, [output / f"RimeWhale-{version}-{arch}{suffix}.dmg" for suffix in ("", "-full")])
