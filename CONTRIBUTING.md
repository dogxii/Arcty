# Contributing to Arcty

Thanks for helping. Bug reports and ideas go in [Issues](https://github.com/dogxii/Arcty/issues). For bigger changes, open an issue first so we can agree on the approach.

## Build from source

You need:

- An Apple Silicon Mac with macOS 14 or later
- Full Xcode 26, with the Metal Toolchain component
- [Homebrew](https://brew.sh)

`GhosttyKit.xcframework` and `zmx` aren't checked into git. Bootstrap them once after cloning:

```bash
# Installs zig and zmx with Homebrew if they're missing, downloads Ghostty 1.4.0
# (SHA-256 verified) and builds Frameworks/GhosttyKit.xcframework (ReleaseFast).
./scripts/bootstrap.sh
```

| Problem | Fix |
| :--- | :--- |
| `metal` not found | `xcodebuild -downloadComponent MetalToolchain` (the script prints the full fix) |
| `zig fetch` fails behind a local proxy (HTTP 400, connection failed) | `./scripts/bootstrap.sh --no-proxy` |
| You need to rebuild the framework | `./scripts/bootstrap.sh --force` |

Then build:

```bash
swift build                          # debug build
./scripts/bundle_app.sh release      # build/Arcty.app, self-contained (~18 MB)
open build/Arcty.app
./scripts/package_dmg.sh             # build/Arcty-arm64.dmg
```

To release, bump `VERSION` and `BUILD` at the top of `scripts/bundle_app.sh` and tag the release `v<VERSION>`. Arcty compares its `VERSION` with the release tags on GitHub to tell people about updates.

## Develop without touching your everyday Arcty

`ARCTY_PROFILE=<name>` keeps state in `~/Library/Application Support/Arcty-<name>` and zmx sessions in `arcty<name>-*`, separate from the Arcty you use every day:

```bash
open -n --env ARCTY_PROFILE=dev build/Arcty.app
```

To exercise agent tracking without spending API usage, run the fake agent in a pane:

```bash
PATH="$PWD/scripts/dev/bin:$PATH" claude "Fix login bug" 10 ask
```

Dev profiles also accept `ARCTY_DEBUG_*` hooks for screenshot-based checks, for example `ARCTY_DEBUG_STEPS="4:split,8:snapshot=/tmp/arcty.png"`. They are documented in `Sources/App/ArctyApp.swift`.

## Translations

The Settings window is translated into Simplified Chinese. The strings live in `Resources/Localizable.xcstrings`, and `bundle_app.sh` compiles them into the app. After you change Settings text, refresh the catalog's keys from the compiler and fill in the new entries (Xcode can edit the file):

```bash
swift build -c release -Xswiftc -emit-localized-strings -Xswiftc -emit-localized-strings-path -Xswiftc /tmp/arcty-strings
xcrun xcstringstool sync Resources/Localizable.xcstrings \
  --stringsdata /tmp/arcty-strings/SettingsView.stringsdata \
  --stringsdata /tmp/arcty-strings/IPhoneSettingsPane.stringsdata \
  --stringsdata /tmp/arcty-strings/ArctySettings.stringsdata
```

To see Arcty in a language without changing your Mac's: `build/Arcty.app/Contents/MacOS/Arcty -AppleLanguages '(zh-Hans)'` (in a dev profile).

## Project layout

| Path | What's there |
| :--- | :--- |
| `Sources/` | The macOS app (SwiftUI and AppKit) |
| `RemoteKit/` | Shared Swift package for Arcty Remote: protocol, Noise encryption, pairing. Run its tests with `swift test --package-path RemoteKit` |
| `iOS/` | The Arcty Remote iPhone app. See [docs/remote/PLAN.md](docs/remote/PLAN.md#ios-app) |
| `relay/` | The Cloudflare Worker that relays Arcty Remote connections. See [relay/README.md](relay/README.md) |
| `scripts/` | Bootstrap, bundling, packaging, icon and dev tools |
| `docs/` | Design notes |

## Design

UI tokens follow [PawKit](https://ui.dogxi.me):

- Neutral gray steps instead of borders.
- One blue accent; green, orange and red are used only for status.
- System sans for UI; monospace only for code.

Fonts, motion and control styles live in `Sources/Theme/DesignSystem.swift`, and colors in `Sources/Theme/ThemeEngine.swift`.

`ARCTY_DEBUG_MARKS=/tmp/marks.png` (in a dev profile) renders every agent avatar at real sizes on dark and light chrome.

The app icon is drawn in code. `./scripts/icon/build_icns.sh` regenerates `Resources/AppIcon.icns`; pass `b` or `c` for the alternate concepts.

## Pull requests

- Keep changes focused, and describe what you tested.
- Test UI changes in a dev profile.
- Match the existing style: plain names, no new dependencies without discussion.
