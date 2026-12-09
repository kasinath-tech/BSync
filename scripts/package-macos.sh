#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
MACOS_DIR="${ROOT_DIR}/macos"
DIST_DIR="${ROOT_DIR}/dist"
STAGE_DIR="${DIST_DIR}/dmg-staging"
APP_BUNDLE="${DIST_DIR}/BSync.app"
DMG_PATH="${DIST_DIR}/BSync-macOS.dmg"

INSTALL_APP=false
if [[ "${1:-}" == "--install" ]]; then
  INSTALL_APP=true
fi

echo "==> Building BSync (release)..."
cd "${MACOS_DIR}"
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"
BINARY_PATH="${BIN_DIR}/BSync"

if [[ ! -x "${BINARY_PATH}" ]]; then
  echo "Error: Built binary not found at ${BINARY_PATH}" >&2
  exit 1
fi

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}" "${STAGE_DIR}" "${DMG_PATH}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"

cp "${BINARY_PATH}" "${APP_BUNDLE}/Contents/MacOS/BSync"
cp "${MACOS_DIR}/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"
chmod +x "${APP_BUNDLE}/Contents/MacOS/BSync"

if [[ -f "${MACOS_DIR}/Resources/AppIcon.icns" ]]; then
  cp "${MACOS_DIR}/Resources/AppIcon.icns" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
else
  swift "${MACOS_DIR}/scripts/generate_icon.swift" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
fi

echo "==> Ad-hoc signing BSync.app..."
codesign --force --deep --sign - --entitlements "${MACOS_DIR}/BSync.entitlements" "${APP_BUNDLE}"

echo "==> Creating compressed disk image ${DMG_PATH}..."
mkdir -p "${STAGE_DIR}"
cp -R "${APP_BUNDLE}" "${STAGE_DIR}/BSync.app"
ln -s /Applications "${STAGE_DIR}/Applications"

hdiutil create \
  -volname "BSync" \
  -srcfolder "${STAGE_DIR}" \
  -ov \
  -format UDZO \
  "${DMG_PATH}"

rm -rf "${STAGE_DIR}"

if [[ "${INSTALL_APP}" == "true" ]]; then
  echo "==> Installing to /Applications/BSync.app..."
  rm -rf /Applications/BSync.app
  cp -R "${APP_BUNDLE}" /Applications/BSync.app
  echo "Installed /Applications/BSync.app"
fi

echo "Done:"
echo "  App: ${APP_BUNDLE}"
echo "  DMG: ${DMG_PATH}"
