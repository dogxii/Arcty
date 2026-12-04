<p align="center"><img src="Resources/AppIcon.png" width="128" alt="Arcty icon"></p>

# Arcty

![Status: Alpha](https://img.shields.io/badge/status-alpha-orange)
![Platform: macOS 14+ Apple Silicon](https://img.shields.io/badge/platform-macOS%2014%2B%20(arm64)-blue)
![License: MIT](https://img.shields.io/badge/license-MIT-green)

> **Alpha Preview (`v0.1.0-alpha.1`)**: Arcty is currently in early **Alpha**. Core terminal rendering, `zmx` session persistence, splits, worktrees, and the review inspector are usable for daily workflows, while APIs, shortcuts, and storage formats may still evolve rapidly.

A lightweight, native macOS terminal workspace (`macOS 14.0+`) combining **Arc-style session organization**, **`opencode-rune`-inspired minimal review aesthetics**, **120Hz GPU rendering via `libghostty`**, and **undying background persistence via `zmx`**.

## Download (Alpha)

Download `Arcty-arm64.dmg` from [GitHub Releases](https://github.com/dogxii/Arcty/releases) and drag **Arcty.app** to **Applications**. Alpha builds aren't notarized by Apple yet, so if macOS says the app can't be opened, run this once. It removes the quarantine flag macOS puts on downloaded apps:

```bash
xattr -cr /Applications/Arcty.app
```

## Getting Started

1. Open Arcty. You start in a terminal tab in your home folder.
2. Start an agent: hover **New Tab** in the sidebar and pick Claude, Codex or another agent you have installed, or press `Cmd+T` for a plain shell.
3. Keep working elsewhere. When an agent needs you or is done, its tab gets a mark and you get a notification; `Cmd+J` takes you there.
4. Optional: pair your iPhone in **Settings › iPhone** to see and answer your agents with Arcty Remote, on the same Wi-Fi or from anywhere (through an end-to-end encrypted relay).

## Highlights

- **Browser-like Session Management**: Spaces (each with its own color that tints the window, Arc-style; right-click a space → Color), Pinned Tabs, drag-and-drop tab reordering, recursive binary Split Panes (`Cmd+D` / `Cmd+Shift+D`), Split **Blueprints** (save & 1-click launch multi-pane agent layouts), Omnibar (`Cmd+L`), and **`Cmd+Shift+T` Undying Tab Restore** (revives closed tabs with live running shells & AI CLIs intact).
- **Zero-Bloat Tab Sleeping**: Automatically frees `GhosttyKit` Metal VRAM on inactive background tabs while embedded `zmx` (`libghostty-vt`) preserves live processes & scrollback in ~2 MB RAM.
- **`opencode-rune` Style Review Inspector (`Cmd+\`)**:
  - Live Git Diff viewer (`+add -del`) — click any line to inject `@file#L<n>` or **Shift+Click** a range to inject `@file#L<start>-<end>` directly into your active `codex` / `claude` / `agy` / `opencode` CLI.
  - **`Cmd+Click` anything** in the terminal (OSC 8 links, `file://`, Codex `sandbox:/...`, `@path`, relative/absolute paths — even wrapped across 3–4 lines in narrow splits) to open files directly in the right Preview panel.
  - Zero-WebView native Markdown (with GFM tables & Mermaid flowcharts), Fit/Zoom Image preview, PDFKit/QuickLook preview + `kqueue` hot-reload and automatic artifact discovery (`docs/`, `~/.claude/plans/`, `~/.gemini/antigravity-cli/brain/`).
- **Settings (`Cmd+,`)**: where new tabs open, space tint strength, split dimming and title bars, which agents the launcher offers, which notifications you get (and after how long a turn counts as "done"), the terminal theme (Dogxi Misty by default, or any of Ghostty's built-in themes) and padding, tab sleeping and how long closed tabs stay restorable. Fonts and key bindings stay in your Ghostty config (`Cmd+Shift+,` reloads it); anything set there, including a `theme =` line, wins over Settings.
- **Multi-Agent CLI & Git Worktree Companion (`claude` / `codex` / `gemini` / `opencode` / `agy` / `copilot` / `cursor-agent` / `amp`)**:
  - Start an agent in one click: hover **New Tab** in the sidebar, or open the Omnibar, and pick from the agents installed on your Mac. The command is typed into your normal shell, so your PATH and rc files apply and you're back at the prompt when the agent exits.
  - Every agent has an avatar (sidebar, pane titles, Omnibar, top bar, notifications) that shows its state: a ring chasing round while it works, a breathing amber ring when it waits for you, a blue check when it's done. Agent logos come from [lobe-icons](https://github.com/lobehub/lobe-icons) (MIT; see `Resources/AgentIcons/NOTICE.md` — the marks belong to their owners). To use your own, put `claude.png` / `.svg` / `.pdf` (named after the agent) in `~/Library/Application Support/Arcty/AgentIcons/` and restart Arcty.
  - Tell agents apart: split panes get a title bar with the agent (`Claude 1`, `Claude 2`, or your own name via `Cmd+Option+R`), its current topic from the terminal title, and folder · branch · port; unfocused splits are dimmed.
  - Know when they need you: each agent is *working*, *needs you* or *done*. Claude Code's title mark updates this instantly; other CLIs are read from their screen. Agents that finish or ask for approval out of sight get a sidebar mark, a Dock badge and a notification that jumps to the pane — `Cmd+J` cycles through them.
  - Native **Git Worktree** aggregation in the Sidebar & Omnibar — 1-click switch, split beside, create sibling worktree branches, and safely remove merged worktrees.
  - Topbar `[● :port]` pills (left-click open in browser, right-click kill port process).
  - **Send to Agent** (`Cmd+Shift+A`): select a failing test or an error in any pane and it lands in your agent's input, fenced and labelled with where it came from, not submitted, so you add your question. Files and Changes send `@path` the same way, to the agent even when a shell has focus.
  - **Prompts** (`Cmd+P`, or `/` in the Omnibar): the tasks you describe again and again, as Markdown files in `<repo>/.arcty/prompts/` (shared with the project) or `~/.config/arcty/prompts/` (yours). Variables `{{diff}}`, `{{selection}}`, `{{file}}`, `{{branch}}`, `{{clipboard}}`, `{{input}}` are filled in when you use one; `agent:` and `worktree: true` in the front matter start it in a new agent tab or a fresh worktree. Enter sends to the open agent, `Cmd+Enter` starts a new one. Format: [docs/design/AGENT-PROMPTS.md](docs/design/AGENT-PROMPTS.md).
  - **Resume past conversations**: type in the Omnibar and conversations Claude Code, Codex, opencode and Antigravity saved on this Mac show up by title, newest and this project's first. Enter opens a tab in the conversation's own folder running the agent's resume command (or goes to the pane it is still open in). Right-click an agent in New Tab for **Continue Last Conversation Here**. Panes remember their agent's conversation: if a restart of the Mac takes the pane's session down mid-conversation, the pane offers **Resume** (quitting an agent yourself isn't an interruption). Read locally from each agent's own files; nothing is sent anywhere.
  - **Agents reply in your language** (Settings › Agents): Claude Code, Codex, Gemini and opencode answer in 简体中文 (or another language) however you start them.
  - See what agents made: `Cmd`-click a path in the terminal and the Inspector's **Files** tab shows it — a file previewed under the tree, a folder of screenshots as a thumbnail grid. `↑` / `↓` flips through files, `Space` opens Quick Look.

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `Cmd+T` / `Cmd+W` / `Cmd+Shift+T` | New Tab / Close Pane or Tab / Reopen Closed Tab (with live `zmx` process) |
| `Cmd+Shift+W` | Close Window (also closes Settings) |
| `Cmd+D` / `Cmd+Shift+D` | Split Right / Split Down |
| `Cmd+[` / `Cmd+]` | Select Previous / Next Pane |
| `Cmd+J` | Go to the next agent that needs you or is done |
| `Cmd+Shift+R` / `Cmd+Option+R` | Rename Tab / Rename Pane |
| `Cmd+F` / `Cmd+G` / `Cmd+Shift+G` | Find in terminal / Next / Previous match |
| `Cmd+Shift+[` / `Cmd+Shift+]` / `Cmd+1..9` | Switch Tabs |
| `Ctrl+Cmd+Up` / `Ctrl+Cmd+Down` | Previous / Next Space |
| `Cmd+L` | Omnibar: tabs (also by agent topic), prompts (`/`), commands (`>`), paths, blueprints, worktrees |
| `Cmd+P` | Prompts |
| `Cmd+Shift+A` | Send the terminal selection to the agent |
| `Cmd+B` / `Cmd+\` | Show or Hide Sidebar / Inspector |
| `Cmd+,` / `Cmd+Shift+,` | Settings / Reload Ghostty Config |
| `Cmd+Click` | Open a URL in the browser; show a file or folder in the Inspector's Files tab |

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

Development: `ARCTY_PROFILE=dev` keeps state (`~/Library/Application Support/Arcty-dev`) and zmx sessions (`arctydev-*`) separate from your everyday Arcty, e.g. `open --env ARCTY_PROFILE=dev build/Arcty.app`. To exercise agent tracking without spending API usage, run the fake agent in a pane: `PATH="$PWD/scripts/dev/bin:$PATH" claude "Fix login bug" 10 ask`.

Design: UI tokens follow [PawKit](https://ui.dogxi.me): neutral gray steps instead of borders, one blue accent, green / orange / red only for status, system sans for UI and monospace only for code. Shared fonts, motion and control styles live in `Sources/Theme/DesignSystem.swift`; colors in `Sources/Theme/ThemeEngine.swift`. `ARCTY_DEBUG_MARKS=/tmp/marks.png` (dev profile) renders every agent avatar at real sizes on dark and light chrome. The app icon is drawn in code: `./scripts/icon/build_icns.sh` regenerates `Resources/AppIcon.icns` (pass `b` or `c` for the alternate concepts).

## License

MIT
