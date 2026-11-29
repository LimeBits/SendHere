#!/usr/bin/env python3
"""在局域网 Gitea 上建一个 release 并把安装包作为附件传上去。

Gitea 的 release 和 GitHub 的是两套独立对象：gh release create 只写 GitHub，
Gitea 必须走它自己的 API。这个脚本只做 Gitea 那一半，publish-release.sh 负责
串起两半。

幂等：tag 上已有 release 就复用，同名附件先删再传，所以重复执行得到的是同一
个状态，不会堆出 asset 副本。

    GITEA_TOKEN=xxx ./Scripts/gitea_release.py --tag v0.1.0-build86 \
        --title "0.1.0 build 86" --notes notes.md pkg.dmg pkg.apk

token 未通过环境变量给出时，从 keychain 读（账号 brucetso）。
"""

from __future__ import annotations

import argparse
import json
import mimetypes
import os
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
import uuid

DEFAULT_URL = "http://192.168.31.102:8418"
DEFAULT_REPO = "brucetso/SendHere"
KEYCHAIN_HOST = "192.168.31.102"


def read_token() -> str:
    token = os.environ.get("GITEA_TOKEN")
    if token:
        return token
    try:
        out = subprocess.check_output(
            ["security", "find-internet-password", "-s", KEYCHAIN_HOST, "-w"],
            text=True,
            stderr=subprocess.DEVNULL,
        )
        return out.strip()
    except (subprocess.CalledProcessError, FileNotFoundError):
        sys.exit(
            "拿不到 Gitea token：设置 GITEA_TOKEN，或先让 keychain 记住 "
            f"{KEYCHAIN_HOST} 的密码。"
        )


class Gitea:
    def __init__(self, url: str, repo: str, token: str) -> None:
        self.base = f"{url.rstrip('/')}/api/v1/repos/{repo}"
        self.token = token

    def call(self, method: str, path: str, payload: bytes | None = None,
             content_type: str = "application/json") -> dict:
        request = urllib.request.Request(
            self.base + path, data=payload, method=method,
            headers={"Authorization": f"token {self.token}"},
        )
        if payload is not None:
            request.add_header("Content-Type", content_type)
        try:
            with urllib.request.urlopen(request, timeout=300) as response:
                body = response.read()
                return json.loads(body) if body else {}
        except urllib.error.HTTPError as error:
            detail = error.read().decode(errors="replace")[:400]
            # 私有仓库在未授权时返回 404 而不是 401，所以把"找不到"和
            # "没权限"分开说清楚，免得下次又误判成仓库不存在。
            if error.code == 404:
                sys.exit(f"Gitea {method} {path} → 404：仓库不存在，或 token 无权访问。\n{detail}")
            sys.exit(f"Gitea {method} {path} → HTTP {error.code}\n{detail}")
        except urllib.error.URLError as error:
            sys.exit(f"连不上 Gitea（{error.reason}）。局域网和 VPN 都确认一下。")

    def find_release(self, tag: str) -> dict | None:
        for release in self.call("GET", "/releases?limit=50"):
            if release.get("tag_name") == tag:
                return release
        return None

    def create_release(self, tag: str, title: str, notes: str) -> dict:
        payload = json.dumps({
            "tag_name": tag,
            "target_commitish": "main",
            "name": title,
            "body": notes,
            "draft": False,
            "prerelease": False,
        }).encode()
        return self.call("POST", "/releases", payload)

    def upload(self, release_id: int, path: str) -> dict:
        name = os.path.basename(path)
        boundary = "----sendhere" + uuid.uuid4().hex
        content_type = mimetypes.guess_type(name)[0] or "application/octet-stream"
        with open(path, "rb") as handle:
            content = handle.read()
        body = b"".join([
            f"--{boundary}\r\n".encode(),
            f'Content-Disposition: form-data; name="attachment"; filename="{name}"\r\n'.encode(),
            f"Content-Type: {content_type}\r\n\r\n".encode(),
            content,
            b"\r\n",
            f"--{boundary}--\r\n".encode(),
        ])
        return self.call(
            "POST",
            f"/releases/{release_id}/assets?name={urllib.parse.quote(name)}",
            body,
            f"multipart/form-data; boundary={boundary}",
        )


def main() -> None:
    parser = argparse.ArgumentParser(description="建 Gitea release 并上传附件")
    parser.add_argument("--tag", required=True, help="例如 v0.1.0-build86")
    parser.add_argument("--title", help="release 标题，默认用 tag")
    parser.add_argument("--notes-file", help="markdown 说明文件")
    parser.add_argument("--url", default=os.environ.get("GITEA_URL", DEFAULT_URL))
    parser.add_argument("--repo", default=os.environ.get("GITEA_REPO", DEFAULT_REPO))
    parser.add_argument("files", nargs="+", help="要上传的附件")
    args = parser.parse_args()

    missing = [path for path in args.files if not os.path.isfile(path)]
    if missing:
        sys.exit("找不到这些文件：" + "、".join(missing))

    notes = ""
    if args.notes_file:
        with open(args.notes_file, encoding="utf-8") as handle:
            notes = handle.read()

    gitea = Gitea(args.url, args.repo, read_token())
    release = gitea.find_release(args.tag)
    if release is None:
        release = gitea.create_release(args.tag, args.title or args.tag, notes)
        print(f"Gitea: 新建 release {args.tag}（id={release['id']}）")
    else:
        print(f"Gitea: 复用已存在的 release {args.tag}（id={release['id']}）")
        if notes and notes.strip() != (release.get("body") or "").strip():
            gitea.call("PATCH", f"/releases/{release['id']}",
                       json.dumps({"body": notes, "name": args.title or release.get("name") or args.tag}).encode())
            print("Gitea: 说明已更新")

    release_id = release["id"]
    existing = {asset["name"]: asset["id"] for asset in gitea.call("GET", f"/releases/{release_id}").get("assets", [])}

    for path in args.files:
        name = os.path.basename(path)
        if name in existing:
            gitea.call("DELETE", f"/releases/{release_id}/assets/{existing[name]}")
        asset = gitea.upload(release_id, path)
        print(f"Gitea: {name}  {asset.get('size', 0) / 1048576:.1f} MB")

    final = gitea.call("GET", f"/releases/{release_id}")
    print(f"Gitea: {final['html_url']}")
    print("Gitea: 附件 " + "、".join(asset["name"] for asset in final.get("assets", [])))


if __name__ == "__main__":
    main()
