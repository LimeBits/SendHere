#!/bin/bash
# publish-release.sh — 把一个 build 同时发到 GitHub 和局域网 Gitea。
#
# 为什么需要脚本：git push 只能同步代码。Release 和附件在两个平台上都是
# 各自的对象，gh release create 只写 GitHub，Gitea 必须走它自己的 API。
# 以前只发一边，结果是「GitHub 提示有新版本、Gitea 上还是三个版本之前」。
#
# 用法：
#   ./Scripts/publish-release.sh                 发 pubspec 里当前的版本
#   ./Scripts/publish-release.sh --notes x.md    指定 release 说明
#   ./Scripts/publish-release.sh --dry-run       只打印要做的事
#
# 幂等：tag 已在远端就跳过，release 已存在就复用，附件覆盖上传。
# 前提：dist/ 里已经有这个 build 的 dmg、arm64 apk 和 ipa；gh 已登录。

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT}"

GH_REPO="LimeBits/SendHere"
DIST="${ROOT}/dist"

NOTES=""
TITLE=""
DRY_RUN=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --notes) NOTES="${2:?--notes 需要一个文件路径}"; shift 2 ;;
    --title) TITLE="${2:?--title 需要一个标题}"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) sed -n '2,16p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "未知参数：$1"; exit 1 ;;
  esac
done

VERSION="$(sed -n 's/^version: *\([0-9][0-9.]*\)+.*/\1/p' pubspec.yaml)"
BUILD="$(sed -n 's/^version: *[0-9][0-9.]*+\([0-9][0-9]*\).*/\1/p' pubspec.yaml)"
if [[ -z "${VERSION}" || -z "${BUILD}" ]]; then
  echo "读不出 pubspec.yaml 里的 version，检查是不是 'version: x.y.z+N' 的格式"
  exit 1
fi

TAG="v${VERSION}-build${BUILD}"
TITLE="${TITLE:-${VERSION} build ${BUILD}}"

# 每个平台取最近打包的那一个；同名多份时以时间最新的为准。
find_one() {
  # shellcheck disable=SC2086
  ls -t $1 2>/dev/null | head -1 || true
}
DMG="$(find_one "${DIST}/SendHere-${VERSION}-build${BUILD}-*.dmg")"
IPA="$(find_one "${DIST}/SendHere-${VERSION}-build${BUILD}-*.ipa")"
APK="$(find_one "${DIST}/SendHere-${VERSION}-build${BUILD}*arm64*.apk")"
if [[ -z "${APK}" ]]; then
  APK="$(find_one "${DIST}/SendHere-${VERSION}-build${BUILD}*.apk")"
fi

echo "→ ${TAG}"
for pair in "dmg:${DMG}" "ipa:${IPA}" "apk:${APK}"; do
  kind="${pair%%:*}"
  path="${pair#*:}"
  if [[ -z "${path}" ]]; then
    echo "  缺少 ${kind}：dist/ 里没有 build ${BUILD} 的 ${kind} 包"
    echo "  更新只在 macOS 上检查，dmg 不能少；三个平台都要有才发。"
    exit 1
  fi
  echo "  $(basename "${path}")"
done

# 附件统一用短名，下载页上不会出现 dist 里那种带时间戳的长文件名。
STAGE="${ROOT}/build/release-${BUILD}"
FILES=(
  "${STAGE}/SendHere-${VERSION}-build${BUILD}.dmg"
  "${STAGE}/SendHere-${VERSION}-build${BUILD}-arm64.apk"
  "${STAGE}/SendHere-${VERSION}-build${BUILD}.ipa"
  "${STAGE}/SHA256SUMS.txt"
)

if [[ ${DRY_RUN} -eq 1 ]]; then
  echo "--- dry-run ---"
  echo "tag:    ${TAG}"
  echo "标题:   ${TITLE}"
  echo "说明:   ${NOTES:-（无）}"
  echo "暂存:   ${STAGE}"
  printf '附件:   %s\n' "$(basename "${FILES[0]}")" "$(basename "${FILES[1]}")" "$(basename "${FILES[2]}")" "$(basename "${FILES[3]}")"
  echo "GitHub: gh release → ${GH_REPO}"
  echo "Gitea:  brucetso/SendHere"
  exit 0
fi

# 工作区里还留着没提交的源码，说明包和代码可能对不上，先停下。
if [[ -n "$(git status --porcelain | grep -v '^??' | grep -v '^ M \.workbuddy/' || true)" ]]; then
  echo "工作区有未提交的改动，先提交再发版（否则包和 tag 对不上）："
  git status --short | grep -v '^??'
  exit 1
fi

mkdir -p "${STAGE}"
cp "${DMG}" "${FILES[0]}"
cp "${APK}" "${FILES[1]}"
cp "${IPA}" "${FILES[2]}"
(cd "${STAGE}" && shasum -a 256 \
  "SendHere-${VERSION}-build${BUILD}.dmg" \
  "SendHere-${VERSION}-build${BUILD}-arm64.apk" \
  "SendHere-${VERSION}-build${BUILD}.ipa" > SHA256SUMS.txt)

# ① 代码和 tag 先落地。两个远程都要有，不然在另一台上 git pull 看不到版本。
for remote in origin github; do
  if [[ -n "$(git ls-remote --heads "${remote}" main 2>/dev/null)" ]] && \
     [[ "$(git rev-parse HEAD)" != "$(git ls-remote "${remote}" main | awk '{print $1}')" ]]; then
    git push "${remote}" main
  fi
done

if ! git rev-parse -q --verify "refs/tags/${TAG}" >/dev/null; then
  git tag -a "${TAG}" -m "SendHere ${VERSION} build ${BUILD}"
fi
for remote in origin github; do
  if [[ -n "$(git ls-remote --tags "${remote}" "${TAG}" 2>/dev/null)" ]]; then
    echo "  tag 已在 ${remote}"
  else
    git push "${remote}" "${TAG}"
  fi
done

# ② GitHub。gh 会自己处理 tag 指向，附件覆盖上传保证重复执行也干净。
GH_ARGS=(--repo "${GH_REPO}")
if [[ -n "${NOTES}" ]]; then GH_ARGS+=(--notes-file "${NOTES}"); else GH_ARGS+=(--notes "${TITLE}"); fi

if gh release view "${TAG}" "${GH_ARGS[@]}" >/dev/null 2>&1; then
  gh release upload "${TAG}" "${GH_ARGS[@]}" --clobber "${FILES[@]}"
  gh release edit "${TAG}" "${GH_ARGS[@]}" --title "${TITLE}"
  echo "GitHub: 已更新 ${TAG}"
else
  gh release create "${TAG}" "${GH_ARGS[@]}" --target main --title "${TITLE}" "${FILES[@]}"
  echo "GitHub: 已创建 ${TAG}"
fi

# ③ Gitea。同一个 tag 在它的数据库里是另一个对象，必须单独建。
GITEA_ARGS=(--tag "${TAG}" --title "${TITLE}")
if [[ -n "${NOTES}" ]]; then GITEA_ARGS+=(--notes-file "${NOTES}"); fi
python3 "${ROOT}/Scripts/gitea_release.py" "${GITEA_ARGS[@]}" "${FILES[@]}"

echo
echo "两个仓库都发完了："
echo "  GitHub  https://github.com/${GH_REPO}/releases/tag/${TAG}"
echo "  Gitea   http://192.168.31.102:8418/brucetso/SendHere/releases/tag/${TAG}"
