"""Publish both installers together. Retry an incomplete draft without deleting assets."""
import hashlib
import json
import re
import subprocess
import time


def checksum(file):
    sha = hashlib.sha256()
    with file.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            sha.update(chunk)
    return "sha256:" + sha.hexdigest()


def release(remote, tag, files):
    match = re.fullmatch(r"(?:git@github\.com:|https://github\.com/)([\w.-]+/[\w.-]+?)(?:\.git)?", remote)
    if not match:
        raise SystemExit("无法从已授权的 origin 确定 GitHub 仓库。")
    repo = match[1]

    def gh(*args):
        return subprocess.check_output(["gh", "release", *args, "--repo", repo], text=True).strip()

    def current():
        info = json.loads(gh("view", tag, "--json", "databaseId"))
        route = f"repos/{repo}/releases/{info['databaseId']}"
        data = json.loads(subprocess.check_output(["gh", "api", "--hostname", "github.com", route]))
        if data["tag_name"] != tag:
            raise SystemExit("Release 标签不符。")
        return data

    expected = {file.name: (file.stat().st_size, checksum(file)) for file in files}
    if len(expected) != 2:
        raise SystemExit("需要两个不同的 DMG。")
    notes = [
        f"## 鲸输入法 {tag} · macOS",
        "打开所选 DMG，双击「安装鲸输入法.app」。适用于 Apple Silicon，需 macOS 13 或更新版本。",
        "",
        "- **精简版** 包含输入法和基础词库。可通过「设置 → 下载离线模型」选择万象、Nova 或同时安装两者。",
        "- **完整版** 文件名以 `-full.dmg` 结尾，含万象和 Nova，安装时无需联网。两个版本共用已验证的模型缓存。",
        "",
        "应用使用本机临时签名，尚未进行 Apple 公证。",
        "",
        "### SHA-256",
        *[f"- `{name}`  `{digest[7:]}`" for name, (_, digest) in expected.items()],
    ]
    versions = json.loads(gh("list", "--limit", "100", "--json", "tagName"))
    if not any(item["tagName"] == tag for item in versions):
        gh("create", tag, "--verify-tag", "--draft", "--title", f"鲸输入法 {tag}", "--notes", "\n".join(notes))
    data = current()
    assets = {asset["name"]: asset for asset in data["assets"]}
    for file in files:
        if file.name not in assets:
            if not data["draft"]:
                raise SystemExit(f"已发布的版本缺少 {file.name}，请检查版本号。")
            print(f"上传 {file.name}", flush=True)
            for attempt in range(3):
                try:
                    gh("upload", tag, str(file))
                    break
                except subprocess.CalledProcessError:
                    # GitHub may have received the file before the connection reset.
                    # Never overwrite an existing attachment on retry.
                    if any(item["name"] == file.name for item in current()["assets"]):
                        break
                    if attempt == 2:
                        raise
                    time.sleep(3 * (attempt + 1))
    data = current()
    assets = {asset["name"]: asset for asset in data["assets"]}
    for name, signature in expected.items():
        asset = assets.get(name, {})
        if asset.get("state") != "uploaded" or (asset.get("size"), asset.get("digest")) != signature:
            raise SystemExit(f"远端文件与本次构建不一致，未覆盖或发布 {name}。")
    if data["draft"]:
        gh("edit", tag, "--draft=false")
        data = current()
    if data["draft"]:
        raise SystemExit("Release 仍为草稿。")
    # Draft attachment URLs use a temporary untagged-* path.
    assets = {asset["name"]: asset for asset in data["assets"]}
    print(data["html_url"])
    for name in expected:
        print(assets[name]["browser_download_url"])
