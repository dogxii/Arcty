# Arcty

![Status: Alpha](https://img.shields.io/badge/status-alpha-orange)
![Platform: macOS 14+ Apple Silicon](https://img.shields.io/badge/platform-macOS%2014%2B%20(arm64)-blue)
![License: MIT](https://img.shields.io/badge/license-MIT-green)

> **Alpha Preview (`v0.1.0-alpha.1`)**: Arcty is currently in early **Alpha**. Core terminal rendering, `zmx` session persistence, splits, worktrees, and the review inspector are usable for daily workflows, while APIs, shortcuts, and storage formats may still evolve rapidly.

A lightweight, native macOS terminal workspace (`macOS 14.0+`) combining **Arc-style session organization**, **`opencode-rune`-inspired minimal review aesthetics**, **120Hz GPU rendering via `libghostty`**, and **undying background persistence via `zmx`**.

## Download (Alpha)

Download `Arcty-arm64.dmg` from [GitHub Releases](https://github.com/dogxii/Arcty/releases), drag **Arcty.app** to **Applications**, and (since Alpha builds are ad-hoc signed without Apple notarization yet) run once if macOS Gatekeeper prompts:

```bash
xattr -cr /Applications/Arcty.app
```

## Highlights

- **Browser-like Session Management**: Spaces, Pinned Tabs, drag-and-drop tab reordering, recursive binary Split Panes (`Cmd+D` / `Cmd+Shift+D`), Split **Blueprints** (save & 1-click launch multi-pane agent layouts), Omnibar (`Cmd+L`), and **`Cmd+Shift+T` Undying Tab Restore** (revives closed tabs with live running shells & AI CLIs intact).
- **Zero-Bloat Tab Sleeping**: Automatically frees `GhosttyKit` Metal VRAM on inactive background tabs while embedded `zmx` (`libghostty-vt`) preserves live processes & scrollback in ~2 MB RAM.
- **`opencode-rune` Style Review Inspector (`Cmd+\`)**:
  - Live Git Diff viewer (`+add -del`) — click any line to inject `@file#L<n>` or **Shift+Click** a range to inject `@file#L<start>-<end>` directly into your active `codex` / `claude` / `agy` / `opencode` CLI.
  - **`Cmd+Click` anything** in the terminal (OSC 8 links, `file://`, Codex `sandbox:/...`, `@path`, relative/absolute paths — even wrapped across 3–4 lines in narrow splits) to open files directly in the right Preview panel.
  - Zero-WebView native Markdown (with GFM tables & Mermaid flowcharts), Fit/Zoom Image preview, PDFKit/QuickLook preview + `kqueue` hot-reload and automatic artifact discovery (`docs/`, `~/.claude/plans/`, `~/.gemini/antigravity-cli/brain/`).
- **Multi-Agent CLI & Git Worktree Companion (`codex` / `claude` / `agy` / `opencode`)**:
  - Real process-tree CLI detection, amber waiting-for-input rings, and desktop notifications.
  - Native **Git Worktree** aggregation in the Sidebar & Omnibar — 1-click switch, split beside, create sibling worktree branches, and safely remove merged worktrees.
  - Topbar `[● :port]` pills (left-click open in browser, right-click kill port process).
  - **`Cmd+E` Native Multi-line Prompt Composer** (AppKit `NSTextView`, clean CJK IME & `Cmd+Enter` bracketed paste) + clipboard screenshot auto-save paste.

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `Cmd+T` / `Cmd+W` / `Cmd+Shift+T` | New Tab / Close Pane or Tab / Reopen Closed Tab (with live `zmx` process) |
| `Cmd+D` / `Cmd+Shift+D` | Split Right / Split Down |
| `Cmd+[` / `Cmd+]` | Cycle Split Pane Focus |
| `Cmd+Shift+[` / `Cmd+Shift+]` / `Cmd+1..9` | Switch Tabs |
| `Cmd+L` | Omnibar (Tabs, Paths, Blueprints, Git Worktrees) |
| `Cmd+B` / `Cmd+\` | Toggle Left Sidebar / Toggle Right Review Inspector |
| `Cmd+E` | Toggle Native Multi-line Prompt Composer |
| `Cmd+Click` | Open URL in browser, directory in Finder, or file in Right Preview |

## Build & Package

Requirements: Apple Silicon Mac, macOS 14+, full Xcode 26 (with the Metal Toolchain component), and [Homebrew](https://brew.sh).

`GhosttyKit.xcframework` and `zmx` are not checked into git. Bootstrap them once after cloning:

```bash
# Installs zig + zmx via Homebrew if missing, downloads Ghostty 1.4.0 (SHA-256 verified),
# and builds Frameworks/GhosttyKit.xcframework (ReleaseFast)
./scripts/bootstrap.sh

# Troubleshooting:
#   'metal' not found       -> xcodebuild -downloadComponent MetalToolchain   (the script prints the full fix)
#   zig fetch fails (HTTP 400 / connection failed behind a local proxy) -> ./scripts/bootstrap.sh --no-proxy
#   rebuild the framework   -> ./scripts/bootstrap.sh --force
```

Then build:

```bash
# Debug build
swift build

# Bundle & launch Release Arcty.app (~18 MB self-contained with libghostty + zmx)
./scripts/bundle_app.sh release
open build/Arcty.app

# Build distributable DMG installer (build/Arcty-arm64.dmg)
./scripts/package_dmg.sh
```

## License

MIT
