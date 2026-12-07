<p align="center">
  <img src="Resources/AppIcon.png" width="112" alt="Arcty icon">
</p>

<h1 align="center">Arcty</h1>

<p align="center">
  A native macOS terminal for working with coding agents.<br>
  See which agent needs you, review what it changed, and answer it from your iPhone.
</p>

<p align="center">
  <a href="https://github.com/dogxii/Arcty/releases"><img src="https://img.shields.io/github/v/release/dogxii/Arcty?include_prereleases&label=release" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B%20·%20Apple%20Silicon-blue" alt="macOS 14+, Apple Silicon">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green" alt="MIT License"></a>
</p>

<p align="center">
  <a href="https://github.com/dogxii/Arcty/releases/latest">Download</a> ·
  <a href="#getting-started">Getting started</a> ·
  <a href="#features">Features</a> ·
  <a href="#keyboard-shortcuts">Shortcuts</a> ·
  <a href="CONTRIBUTING.md">Build from source</a>
</p>

<p align="center">
  <img src="docs/images/arcty.png" alt="Arcty with Claude Code waiting for approval, Codex working in a split beside it, Gemini done in another tab, and the Changes inspector showing a diff">
</p>

> [!NOTE]
> Arcty is in **alpha**. It's usable every day, but layouts, shortcuts and saved state may still change between releases.

## Why Arcty

Running several agents at once in an ordinary terminal means clicking through tabs to find the one waiting for you. Arcty is built around that work:

- **Every agent shows its state.** Each agent's avatar shows whether it is working, needs you, or is done. You get a notification and a Dock badge, and `⌘J` jumps to the agent that needs you.
- **Sessions never die.** Every pane runs in a [zmx](https://github.com/neurosnap/zmx) session. Closing a tab or quitting Arcty leaves your shells and agents running, and `⌘⇧T` brings a closed tab back as it was.
- **Review without leaving the terminal.** The Inspector shows live git changes and files. Click a changed line to send `@file#L12` to your agent.
- **Fast and native.** Rendering is GPU-accelerated through [libghostty](https://github.com/ghostty-org/ghostty), and the UI is SwiftUI and AppKit, with no web views.

Works with Claude Code, Codex, Gemini CLI, opencode, Antigravity (`agy`), GitHub Copilot CLI, Cursor Agent and Amp.

## Install

1. Download **`Arcty-arm64.dmg`** from the [latest release](https://github.com/dogxii/Arcty/releases/latest). It is self-contained and includes libghostty and zmx, so you don't need Ghostty or Homebrew.
2. Open it and drag **Arcty** into **Applications**.
3. Alpha builds aren't notarized by Apple yet. If macOS says Arcty can't be opened, run this once. It removes the quarantine flag macOS adds to downloaded apps:

   ```bash
   xattr -cr /Applications/Arcty.app
   ```

Requires macOS 14 or later on Apple Silicon.

**Updating:** Arcty tells you when a new version is out (**Settings › General**, or **Arcty › Check for Updates…**). Download it and replace the app; your tabs and running sessions are kept.

## Getting started

1. Open Arcty. You start in a terminal tab in your home folder.
2. Start an agent. Hover **New Tab** in the sidebar and pick one of the agents installed on your Mac, or press `⌘T` for a plain shell.
3. Keep working elsewhere. When an agent needs you or is done, its tab gets a mark and you get a notification. `⌘J` takes you to it.
4. Optional: pair your iPhone in **Settings › iPhone** to follow and answer your agents from anywhere (see [Arcty Remote](#arcty-remote-iphone)).

## Features

### Agents

- **Live status:** each agent shows a ring while it works, an amber ring when it waits for you, and a check when it's done. Claude Code reports its state through the terminal title; for other CLIs, Arcty reads their screen.
- **One-click agent tabs:** start agents from **New Tab** or the Omnibar (`⌘L`). The command runs in your normal shell, so your `PATH` and rc files apply.
- **Clear names:** split panes get a title bar with the agent, its current topic, and folder · branch · port. Unfocused splits are dimmed.
- **Resume past conversations:** type part of a conversation's title in the Omnibar to find conversations your agents saved on this Mac and pick one up. If a restart cuts a conversation off, its pane offers **Resume**.
- **Send to Agent (`⌘⇧A`):** select an error or a failing test in any pane, and it lands in your agent's input, labelled with its source and not yet sent, so you can add your question.
- **Prompts (`⌘P`):** reusable Markdown prompts with variables such as `{{diff}}`, `{{selection}}` and `{{branch}}`. They live in `<repo>/.arcty/prompts/` or `~/.config/arcty/prompts/`. A prompt can start a new agent, even in a fresh git worktree. See the [format](docs/design/AGENT-PROMPTS.md).
- **Agents reply in your language:** opt in under **Settings › Agents**, and you can remove it cleanly.

### Workspace

- **Spaces, tabs and splits:** each space has its own color, which tints the window. You also get pinned tabs, drag-to-reorder, and splits (`⌘D` / `⌘⇧D`). **Blueprints** save a multi-pane layout and reopen it in one click.
- **Omnibar (`⌘L`):** jump to tabs (also by agent topic), prompts (`/`), commands (`>`), paths, blueprints and worktrees.
- **Git worktrees:** switch to a worktree, open it beside the current pane, create a sibling branch, or remove a merged worktree, all from the sidebar.
- **Inspector (`⌘\`):**
  - **Changes** shows live diffs. Click a line, or Shift-click a range, to reference it in your agent.
  - **Files** has a file tree with previews: Markdown (with tables and Mermaid), images, PDFs and Quick Look. `⌘`-click any path in the terminal, even one that wraps across lines, to reveal it here.
- **Port pills:** dev servers show up in the top bar. Click one to open it in the browser; right-click to stop the process.
- **Tab sleeping:** background tabs release GPU memory while their processes keep running.

### Arcty Remote (iPhone)

A companion iPhone app that shows every agent on your Mac, which one needs you, and its screen. From the phone you can approve, pick an option, type a reply, interrupt, or send a photo. Claude Code and Codex conversations read as a chat, and you can start an agent in a new tab or close one.

- **Pairing:** scan a QR code in **Settings › iPhone**. Only phones you pair can connect, and you can remove them one by one.
- **Connection:** on the same Wi-Fi the phone connects to your Mac directly. From anywhere else it can use [Tailscale](https://tailscale.com), if both devices are on it, or your own relay, which you deploy on Cloudflare's free plan with one click (**Settings › iPhone › Set Up on Cloudflare…**, or [here](relay/README.md)). The relay only passes the end-to-end encrypted connection along, so it can't read or change anything.
- **Alerts:** the phone tells you when an agent needs you or is done, and its icon badge counts them. Until Arcty has a push service, it hears from your Mac only while the app is open, for half a minute after you leave it, and in occasional background checks.
- **Availability:** the app isn't on the App Store yet. Build it from [`iOS/`](docs/remote/PLAN.md#ios-app).

### Terminal

- Ghostty's rendering, fonts and key bindings, plus in-pane search (`⌘F`) and VoiceOver support.
- The default theme is Dogxi Misty. You can pick any of Ghostty's built-in themes in **Settings › Terminal**.
- Your existing Ghostty config is used if you have one, and it takes priority over Settings. `⌘⇧,` reloads it.

## Privacy

Arcty runs on your Mac. It reads agent conversations locally and read-only, and it collects no analytics. It changes an agent's configuration only for features you turn on, such as replying in your language. It goes online for two things only: a daily look at the list of releases on GitHub (you can turn it off in Settings › General), and Arcty Remote, which is off until you enable it, is end-to-end encrypted, and uses a relay only if you deploy your own.

## Keyboard shortcuts

| Shortcut | Action |
| :--- | :--- |
| `⌘T` / `⌘W` / `⌘⇧T` | New tab / Close pane or tab / Reopen closed tab |
| `⌘D` / `⌘⇧D` | Split right / Split down |
| `⌘[` / `⌘]` | Previous / Next pane |
| `⌘1`…`⌘9`, `⌘⇧[` / `⌘⇧]` | Switch tabs |
| `⌃⌘↑` / `⌃⌘↓` | Previous / Next space |
| `⌘J` | Go to the next agent that needs you or is done |
| `⌘L` | Omnibar |
| `⌘P` | Prompts |
| `⌘⇧A` | Send the selection to the agent |
| `⌘F` / `⌘G` / `⌘⇧G` | Find / Next / Previous match |
| `⌘⇧R` / `⌥⌘R` | Rename tab / Rename pane |
| `⌘B` / `⌘\` | Toggle sidebar / Toggle Inspector |
| `⌘,` / `⌘⇧,` | Settings / Reload Ghostty config |
| `⌘⇧W` | Close window |
| `⌘`-click | Open a URL, or reveal a file or folder in the Inspector |

## FAQ

**Do I need Ghostty installed?**
No. Arcty includes libghostty along with Ghostty's themes and terminfo. If you already use Ghostty, Arcty reads your config.

**What happens to my sessions when I quit Arcty?**
They keep running in zmx. When you reopen Arcty, every tab reattaches to its session. Closing a pane ends its session once the pane can no longer be reopened. You can set how long that is in **Settings**.

**Can I use my own agent icon?**
Yes. Put `claude.png`, `.svg` or `.pdf` (named after the agent) in `~/Library/Application Support/Arcty/AgentIcons/`, then restart Arcty.

## Contributing

Bug reports and ideas are welcome in [Issues](https://github.com/dogxii/Arcty/issues). To build Arcty, run it with a separate development profile, or work on the iPhone app, see [CONTRIBUTING.md](CONTRIBUTING.md).

## Acknowledgments

- [Ghostty](https://github.com/ghostty-org/ghostty) for libghostty, the terminal at the core of Arcty
- [zmx](https://github.com/neurosnap/zmx) for persistent sessions
- [lobe-icons](https://github.com/lobehub/lobe-icons) for agent logos (MIT; the marks belong to their owners, see [NOTICE](Resources/AgentIcons/NOTICE.md))
- [Arc](https://arc.net) for the idea of spaces

## License

[MIT](LICENSE)
