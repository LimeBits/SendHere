#!/usr/bin/env bash
# Build and package a Development-signed iOS IPA with a timestamped filename.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="SendHere"
BUNDLE_ID="com.brucetso.sendhere"
DIST_DIR="${SENDHERE_DIST_DIR:-${ROOT_DIR}/dist}"
PROFILE_PATH="${SENDHERE_IOS_PROFILE:-${HOME}/Downloads/MyDevProfile.mobileprovision}"
# Use the SHA-1 fingerprint to avoid ambiguity when Keychain contains multiple
# certificates with the same Apple Development display name.
SIGNING_IDENTITY="${SENDHERE_IOS_SIGNING_IDENTITY:-CCE7FDA6BDA84747027DEA56D56B9CA1F36882C6}"
VERSION="$(grep '^version:' "${ROOT_DIR}/pubspec.yaml" | awk '{print $2}' | cut -d+ -f1)"
BUILD="$(grep '^version:' "${ROOT_DIR}/pubspec.yaml" | awk '{print $2}' | cut -d+ -f2)"
STAMP="$(date '+%Y%m%d-%H%M')"
IPA_PATH="${DIST_DIR}/${APP_NAME}-${VERSION}-build${BUILD}-${STAMP}.ipa"
WORK_DIR="${ROOT_DIR}/build/ios/ipa-payload-${BUILD}-${STAMP}-$$"
APP_PATH="${WORK_DIR}/Payload/${APP_NAME}.app"
ENTITLEMENTS_PATH="${ROOT_DIR}/build/ios/sendhere-entitlements.plist"

if [[ ! -f "${PROFILE_PATH}" ]]; then
  printf 'error: iOS provisioning profile not found: %s\n' "${PROFILE_PATH}" >&2
  printf 'Set SENDHERE_IOS_PROFILE to its .mobileprovision path.\n' >&2
  exit 1
fi

mkdir -p "${DIST_DIR}"
printf '→ Building iOS release app...\n'
(cd "${ROOT_DIR}" && flutter build ios --release --no-codesign)

# Use an isolated staging directory instead of deleting the previous payload.
mkdir -p "${WORK_DIR}/Payload"
mkdir -p "${APP_PATH}"
# Xcode incremental builds can leave a retired .appex in Runner.app. iOS now
# imports documents into the containing app, so never ship that old direct
# sender alongside the new Open In / Copy to entry.
rsync -a --exclude='/PlugIns/SendHereShare.appex' \
  "${ROOT_DIR}/build/ios/iphoneos/Runner.app/" "${APP_PATH}/"
cp "${PROFILE_PATH}" "${APP_PATH}/embedded.mobileprovision"

security cms -D -i "${PROFILE_PATH}" 2>/dev/null |
  plutil -extract Entitlements xml1 -o "${ENTITLEMENTS_PATH}" -
TEAM_ID="$(security cms -D -i "${PROFILE_PATH}" 2>/dev/null |
  plutil -extract TeamIdentifier.0 raw -)"
plutil -replace application-identifier -string "${TEAM_ID}.${BUNDLE_ID}" "${ENTITLEMENTS_PATH}"
plutil -replace keychain-access-groups -xml "<array><string>${TEAM_ID}.${BUNDLE_ID}</string></array>" "${ENTITLEMENTS_PATH}"

printf '→ Signing IPA with development certificate...\n'
# Each embedded extension is a separate executable with its own identifier.
# Sign inside-out; --deep on the containing app alone uses the wrong app ID.
for FRAMEWORK in "${APP_PATH}"/Frameworks/*.framework; do
  [[ -d "${FRAMEWORK}" ]] || continue
  codesign --force --sign "${SIGNING_IDENTITY}" "${FRAMEWORK}"
done
for EXTENSION in "${APP_PATH}"/PlugIns/*.appex; do
  [[ -d "${EXTENSION}" ]] || continue
  EXTENSION_ID="$(plutil -extract CFBundleIdentifier raw "${EXTENSION}/Info.plist")"
  EXTENSION_ENTITLEMENTS="${ROOT_DIR}/build/ios/${EXTENSION_ID}.entitlements.plist"
  cp "${ENTITLEMENTS_PATH}" "${EXTENSION_ENTITLEMENTS}"
  plutil -replace application-identifier -string "${TEAM_ID}.${EXTENSION_ID}" "${EXTENSION_ENTITLEMENTS}"
  plutil -replace keychain-access-groups -xml "<array><string>${TEAM_ID}.${EXTENSION_ID}</string></array>" "${EXTENSION_ENTITLEMENTS}"
  cp "${PROFILE_PATH}" "${EXTENSION}/embedded.mobileprovision"
  codesign --force --sign "${SIGNING_IDENTITY}" --entitlements "${EXTENSION_ENTITLEMENTS}" "${EXTENSION}"
  codesign --verify --strict "${EXTENSION}"
done
codesign --force --sign "${SIGNING_IDENTITY}" \
  --entitlements "${ENTITLEMENTS_PATH}" "${APP_PATH}"
codesign --verify --deep --strict --verbose=2 "${APP_PATH}"

rm -f "${IPA_PATH}" "${IPA_PATH}.sha256"
(cd "${WORK_DIR}" && zip -qry "${IPA_PATH}" Payload)
unzip -t "${IPA_PATH}" >/dev/null
(cd "${DIST_DIR}" && shasum -a 256 "$(basename "${IPA_PATH}")" > "$(basename "${IPA_PATH}").sha256")
printf '✓ IPA ready: %s\n' "${IPA_PATH}"
