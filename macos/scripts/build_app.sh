#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MACOS_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
BUILD_DIR="${MACOS_DIR}/.build/release"
DIST_DIR="${MACOS_DIR}/dist"
APP_BUNDLE="${DIST_DIR}/BSync.app"

echo "Building BSync (release)..."
cd "${MACOS_DIR}"
swift build -c release

echo "Packaging ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS"
mkdir -p "${APP_BUNDLE}/Contents/Resources"

cp "${BUILD_DIR}/BSync" "${APP_BUNDLE}/Contents/MacOS/BSync"
cp "${MACOS_DIR}/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"
chmod +x "${APP_BUNDLE}/Contents/MacOS/BSync"

if [[ -f "${MACOS_DIR}/Resources/AppIcon.icns" ]]; then
  cp "${MACOS_DIR}/Resources/AppIcon.icns" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
else
  swift "${MACOS_DIR}/scripts/generate_icon.swift" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
fi

echo "Signing BSync.app with Bluetooth entitlements..."
codesign --force --sign - --entitlements "${MACOS_DIR}/BSync.entitlements" "${APP_BUNDLE}"

echo "Done: ${APP_BUNDLE}"
