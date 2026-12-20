#!/bin/bash
# Builds QuadPane and packages it as build/QuadPane.app. Needs only the Xcode Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="QuadPane"
APP="build/${APP_NAME}.app"

echo "==> Building (the first build takes longer)"
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

echo "==> Packaging ${APP}"
mkdir -p build
# Quit any running copy first; otherwise `open` just re-activates the old one.
pkill -x "${APP_NAME}" 2>/dev/null && sleep 1 || true
rm -rf "${APP}" build/.old-*.app
mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources"
cp "${BIN_DIR}/${APP_NAME}" "${APP}/Contents/MacOS/${APP_NAME}"
cp Info.plist "${APP}/Contents/Info.plist"
cp Assets/AppIcon.icns "${APP}/Contents/Resources/AppIcon.icns"

# Sign with a stable local identity when one exists, so macOS keeps the app's privacy
# permissions across rebuilds. Create it once in Keychain Access (Certificate Assistant >
# Create a Certificate: name "QuadPane Dev", Self-Signed Root, Code Signing).
# Without it the app is ad-hoc signed, and every rebuild looks like a new app to macOS.
SIGN_IDENTITY="QuadPane Dev"
if security find-identity -p codesigning 2>/dev/null | grep -q "${SIGN_IDENTITY}"; then
  codesign --force --sign "${SIGN_IDENTITY}" "${APP}" && echo "==> Signed with ${SIGN_IDENTITY}"
else
  codesign --force --sign - "${APP}" >/dev/null 2>&1 || echo "(signing skipped)"
  echo "==> Ad-hoc signed (permissions reset on each rebuild; see the comment in build.sh)"
fi

echo "==> Done: $(pwd)/${APP}"
if [ "${1:-}" != "--no-open" ]; then
  open "${APP}"
fi
