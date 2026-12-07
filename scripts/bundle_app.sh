#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Arcty"
# The release tag without its "v". Bump VERSION and BUILD for each release: Arcty compares
# VERSION with the tags on GitHub to tell people about updates.
VERSION="0.1.0-alpha.6"
BUILD="6"
BUILD_CONFIG="${1:-debug}"
APP_BUNDLE="$ROOT_DIR/build/${APP_NAME}.app"

cd "$ROOT_DIR"

if [ ! -d "$ROOT_DIR/Frameworks/GhosttyKit.xcframework" ]; then
    echo "error: Frameworks/GhosttyKit.xcframework is missing. Run ./scripts/bootstrap.sh first." >&2
    exit 1
fi

echo "==> Building Swift binary ($BUILD_CONFIG)..."
TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/arcty-clang-cache SWIFTPM_MODULECACHE_OVERRIDE=/tmp/arcty-spm-cache swift build -c "$BUILD_CONFIG" --disable-sandbox
BIN_PATH="$(TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/arcty-clang-cache SWIFTPM_MODULECACHE_OVERRIDE=/tmp/arcty-spm-cache swift build -c "$BUILD_CONFIG" --disable-sandbox --show-bin-path)/${APP_NAME}"

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Helpers"
mkdir -p "$APP_BUNDLE/Contents/Resources"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/${APP_NAME}"

cp "$ROOT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
cp -R "$ROOT_DIR/Resources/AgentIcons" "$APP_BUNDLE/Contents/Resources/AgentIcons"
# Translations (so far the Settings window): <lang>.lproj/Localizable.strings for Bundle.main.
xcrun xcstringstool compile "$ROOT_DIR/Resources/Localizable.xcstrings" --output-directory "$APP_BUNDLE/Contents/Resources"

# Everything Ghostty looks up under GHOSTTY_RESOURCES_DIR must ship in the bundle; a missing piece
# only shows on machines without Ghostty.app's own resources in the environment.
#   terminfo: shells get TERM=xterm-ghostty; without the entry zsh can't move the cursor
#             (typed characters seem doubled, Delete and Space misdraw).
#   themes:   `theme = …` in the user's Ghostty config silently falls back to default colors.
GHOSTTY_SHARE="$ROOT_DIR/.build-deps/ghostty-1.4.0/zig-out/share"
for need in ghostty/shell-integration ghostty/themes terminfo; do
    if [ ! -d "$GHOSTTY_SHARE/$need" ]; then
        echo "error: Ghostty resources missing ($GHOSTTY_SHARE/$need). Run ./scripts/bootstrap.sh --force." >&2
        exit 1
    fi
done
cp -R "$GHOSTTY_SHARE/ghostty" "$APP_BUNDLE/Contents/Resources/ghostty"
cp -R "$GHOSTTY_SHARE/terminfo" "$APP_BUNDLE/Contents/Resources/terminfo"

if command -v zmx >/dev/null 2>&1; then
    cp "$(command -v zmx)" "$APP_BUNDLE/Contents/Helpers/zmx"
    chmod +x "$APP_BUNDLE/Contents/Helpers/zmx"
elif [ -x "/opt/homebrew/bin/zmx" ]; then
    cp "/opt/homebrew/bin/zmx" "$APP_BUNDLE/Contents/Helpers/zmx"
    chmod +x "$APP_BUNDLE/Contents/Helpers/zmx"
else
    echo "warning: zmx not found; Arcty.app will have no session persistence. Run ./scripts/bootstrap.sh." >&2
fi

cat > "$APP_BUNDLE/Contents/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>zh-Hans</string>
    </array>
    <key>CFBundleExecutable</key>
    <string>Arcty</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>dev.arcty.terminal</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Arcty</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION%%-*}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD}</string>
    <key>ArctyVersion</key>
    <string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHumanReadableCopyright</key>
    <string>Arcty — a calm home for your terminal agents.</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
</dict>
</plist>
EOF

echo "==> Ad-hoc code signing ${APP_BUNDLE}..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "==> Done! Launch with:"
echo "    open \"$APP_BUNDLE\""
