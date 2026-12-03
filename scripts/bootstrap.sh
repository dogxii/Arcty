#!/usr/bin/env bash
# Fetch and build the native dependencies that are not checked into git:
#
#   Frameworks/GhosttyKit.xcframework   libghostty, built from the official Ghostty source with zig
#   zmx                                 session persistence daemon (Homebrew); bundle_app.sh copies
#                                       it into Arcty.app/Contents/Helpers/zmx
#
# Usage: scripts/bootstrap.sh [--force] [--no-proxy]
#   --force      rebuild GhosttyKit.xcframework even if it already exists
#   --no-proxy   unset http(s)_proxy / all_proxy for the zig build (some local proxies make
#                zig's package fetcher fail with "400 Bad Request" or "server connection failed")
set -euo pipefail

GHOSTTY_VERSION="1.4.0"
GHOSTTY_SHA256="cb188ac6c3a8278d5fd7bfef15d8c017104c87f638b5560eb38024a71ae0f005"
GHOSTTY_URL="https://release.files.ghostty.org/${GHOSTTY_VERSION}/ghostty-${GHOSTTY_VERSION}.tar.gz"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEPS_DIR="${ROOT_DIR}/.build-deps"
GHOSTTY_TARBALL="${DEPS_DIR}/ghostty-${GHOSTTY_VERSION}.tar.gz"
GHOSTTY_SRC="${DEPS_DIR}/ghostty-${GHOSTTY_VERSION}"
XCFRAMEWORK_DEST="${ROOT_DIR}/Frameworks/GhosttyKit.xcframework"

FORCE=0
NO_PROXY=0
for arg in "$@"; do
    case "$arg" in
        --force) FORCE=1 ;;
        --no-proxy) NO_PROXY=1 ;;
        -h|--help) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $arg (see --help)" >&2; exit 2 ;;
    esac
done

step() { printf '\n==> %s\n' "$*"; }
die() { printf '\nerror: %s\n' "$*" >&2; exit 1; }

# --- Platform ----------------------------------------------------------------
step "Checking platform"
[ "$(uname -s)" = "Darwin" ] || die "Arcty only builds on macOS."
[ "$(uname -m)" = "arm64" ] || die "Arcty currently targets Apple Silicon (arm64) only."
echo "macOS $(sw_vers -productVersion) ($(uname -m))"

# --- Xcode + Metal toolchain -------------------------------------------------
step "Checking Xcode and the Metal toolchain"
DEV_DIR="$(xcode-select -p 2>/dev/null || true)"
case "$DEV_DIR" in
    *CommandLineTools*|"") die "Full Xcode is required (Ghostty compiles Metal shaders). Install Xcode, then run:
    sudo xcode-select -s /Applications/Xcode.app/Contents/Developer" ;;
esac
xcodebuild -version | head -n 1

metal_ok() { xcrun -sdk macosx metal --version >/dev/null 2>&1; }
if ! metal_ok; then
    # Xcode 26 ships Metal as a downloadable component. Right after the download, xcrun sometimes
    # still can't see it until the cryptex is mounted; point it at the mounted volume if present.
    CRYPTEX="/Volumes/MetalToolchainCryptex"
    if [ -z "${EXTERNAL_TOOLCHAINS_DIR:-}" ] && [ -d "${CRYPTEX}/Metal.xctoolchain" ]; then
        export EXTERNAL_TOOLCHAINS_DIR="$CRYPTEX"
    fi
fi
if ! metal_ok; then
    die "The Metal compiler isn't available. Install it with:
    xcodebuild -downloadComponent MetalToolchain
If xcrun still can't find 'metal' afterwards, mount the downloaded toolchain and re-run:
    hdiutil attach -nobrowse /System/Library/AssetsV2/com_apple_MobileAsset_MetalToolchain/*.asset/AssetData/Restore/*.dmg
    EXTERNAL_TOOLCHAINS_DIR=/Volumes/MetalToolchainCryptex $0"
fi
xcrun -sdk macosx metal --version | head -n 1

# --- Homebrew tools (zig, zmx) -----------------------------------------------
find_tool() {
    command -v "$1" 2>/dev/null && return 0
    for p in "/opt/homebrew/bin/$1" "/usr/local/bin/$1"; do
        [ -x "$p" ] && { echo "$p"; return 0; }
    done
    return 1
}

brew_install() {
    local formula="$1"
    local brew
    brew="$(find_tool brew)" || die "Homebrew is required to install ${formula}: https://brew.sh"
    echo "Installing ${formula} with Homebrew..."
    "$brew" install "$formula"
}

step "Checking zmx"
ZMX="$(find_tool zmx)" || { brew_install neurosnap/tap/zmx; ZMX="$(find_tool zmx)"; } || die "zmx not found after install."
echo "zmx: ${ZMX}"

step "Checking zig"
ZIG="$(find_tool zig)" || { brew_install zig; ZIG="$(find_tool zig)"; } || die "zig not found after install."
echo "zig: ${ZIG} ($("$ZIG" version))"

# --- Ghostty source ----------------------------------------------------------
mkdir -p "$DEPS_DIR"

sha_ok() { [ "$(shasum -a 256 "$GHOSTTY_TARBALL" | awk '{print $1}')" = "$GHOSTTY_SHA256" ]; }

step "Fetching Ghostty ${GHOSTTY_VERSION} source"
if [ -f "$GHOSTTY_TARBALL" ] && sha_ok; then
    echo "Using cached ${GHOSTTY_TARBALL}"
else
    rm -f "$GHOSTTY_TARBALL"
    curl -fL --progress-bar -o "$GHOSTTY_TARBALL" "$GHOSTTY_URL"
    sha_ok || { rm -f "$GHOSTTY_TARBALL"; die "SHA-256 mismatch for ${GHOSTTY_URL}"; }
fi

if [ ! -d "$GHOSTTY_SRC" ] || [ "$FORCE" = 1 ]; then
    rm -rf "$GHOSTTY_SRC"
    tar -xzf "$GHOSTTY_TARBALL" -C "$DEPS_DIR"
fi
[ -f "${GHOSTTY_SRC}/build.zig" ] || die "Unexpected tarball layout: ${GHOSTTY_SRC}/build.zig is missing."

# Ghostty pins the zig version it builds with; other minor versions usually fail to compile.
ZIG_REQUIRED="$(sed -n 's/.*minimum_zig_version *= *"\([^"]*\)".*/\1/p' "${GHOSTTY_SRC}/build.zig.zon")"
ZIG_HAVE="$("$ZIG" version)"
if [ -n "$ZIG_REQUIRED" ] && [ "${ZIG_HAVE%.*}" != "${ZIG_REQUIRED%.*}" ]; then
    die "Ghostty ${GHOSTTY_VERSION} needs zig ${ZIG_REQUIRED}, but ${ZIG} is ${ZIG_HAVE}.
Install zig ${ZIG_REQUIRED} (e.g. from https://ziglang.org/download/) and put it first on PATH."
fi

# --- GhosttyKit.xcframework --------------------------------------------------
step "Building GhosttyKit.xcframework"
if [ -d "$XCFRAMEWORK_DEST" ] && [ "$FORCE" = 0 ]; then
    echo "Already present at ${XCFRAMEWORK_DEST} (use --force to rebuild)"
else
    if [ "$NO_PROXY" = 1 ]; then
        unset http_proxy https_proxy all_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY
    fi
    (
        cd "$GHOSTTY_SRC"
        "$ZIG" build \
            -Demit-xcframework=true \
            -Dxcframework-target=native \
            -Demit-macos-app=false \
            -Demit-docs=false \
            -Di18n=false \
            -Demit-themes=false \
            -Doptimize=ReleaseFast
    ) || die "zig build failed. If it failed while fetching packages (HTTP 400 / connection failed),
re-run with --no-proxy. If it failed on 'metal', see the Metal toolchain hint above."

    BUILT="${GHOSTTY_SRC}/macos/GhosttyKit.xcframework"
    [ -d "$BUILT" ] || die "zig build succeeded but ${BUILT} was not produced."
    mkdir -p "$(dirname "$XCFRAMEWORK_DEST")"
    rm -rf "$XCFRAMEWORK_DEST"
    cp -R "$BUILT" "$XCFRAMEWORK_DEST"
    echo "Installed ${XCFRAMEWORK_DEST}"
fi

if [ ! -d "${GHOSTTY_SRC}/zig-out/share/ghostty/shell-integration" ]; then
    echo "warning: ${GHOSTTY_SRC}/zig-out/share/ghostty/shell-integration is missing;"
    echo "         Arcty.app will be bundled without Ghostty shell integration."
fi

step "Done"
cat <<EOF
Next:
    swift build                          # debug build
    ./scripts/bundle_app.sh release      # build/Arcty.app
    ./scripts/package_dmg.sh             # build/Arcty-arm64.dmg
EOF
