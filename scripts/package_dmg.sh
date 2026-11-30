#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_BUNDLE="${ROOT_DIR}/build/Arcty.app"
STAGING_DIR="${ROOT_DIR}/build/dmg-staging"
DMG_PATH="${ROOT_DIR}/build/Arcty-arm64.dmg"

echo "==> Building Release Arcty.app..."
"${ROOT_DIR}/scripts/bundle_app.sh" release

echo "==> Preparing DMG staging directory..."
rm -rf "${STAGING_DIR}" "${DMG_PATH}"
mkdir -p "${STAGING_DIR}"
cp -R "${APP_BUNDLE}" "${STAGING_DIR}/Arcty.app"
ln -s /Applications "${STAGING_DIR}/Applications"

echo "==> Creating compressed DMG at ${DMG_PATH}..."
hdiutil create \
  -volname "Arcty" \
  -srcfolder "${STAGING_DIR}" \
  -ov \
  -format UDZO \
  "${DMG_PATH}"

rm -rf "${STAGING_DIR}"
ls -lh "${DMG_PATH}"
echo "==> Done! Distributable DMG ready at: ${DMG_PATH}"
