# Arcty Remote — iPhone companion

Goal: from an iPhone, see every agent running in Arcty on your Mac, know which one needs you, read
its screen, and answer it (approve, pick an option, type a reply, interrupt). Shipped on the App
Store. No Arcty-run server for the core experience; the Mac is the server.

## Principles

- **Off by default, explicit pairing.** Remote input into a terminal is remote code execution by
  design. The Mac listens only after the user turns it on, and only answers phones it paired with
  by QR code. Devices can be revoked one by one.
- **End-to-end encrypted**, on the same Wi-Fi and through the relay alike (`Noise_IK_25519_ChaChaPoly_SHA256`
  on CryptoKit primitives, over TCP or inside the relay's WebSocket).
- **Cheap on the Mac.** While no phone is connected, nothing runs but one idle socket to the
  relay (a ping every 30 s). While one is, state is pushed
  on change (debounced) and a screen is polled only for the pane the phone is looking at.
- **Reuse zmx.** `zmx history <s> --vt --screen` is the screen, `zmx send` is the keyboard. No
  second terminal emulator on the Mac side.
- **Shared code.** `RemoteKit` (Swift package) holds the protocol, crypto and models; the Mac app
  and the iOS app both depend on it.

## Architecture

```
iPhone (ArctyRemote, SwiftUI)                       Mac (Arcty)
  NWBrowser _arcty._tcp / hosts from QR  ──TCP─▶  NWListener :47821 (+ Bonjour)
  elsewhere: relay room                   ──WSS─▶  relay ◀──WSS── Mac's standing link
  RemoteKit.NoiseIK initiator                       RemoteKit.NoiseIK responder
  ClientMessage (JSON) ───────────────────────▶   RemoteServer
                                                     ├─ state  ← WorkspaceStore (debounced)
  ServerMessage (JSON) ◀───────────────────────     ├─ screen ← zmx history --vt --screen
                                                     └─ input  → zmx send
```

### Pairing

1. Mac › Settings › iPhone: "Allow iPhone to connect" → shows a QR code:
   `arcty://pair?v=1&id=<macID>&n=<name>&k=<mac static pubkey>&c=<one-time code>&p=<port>&h=<hosts>`
   (the code is single use and expires after 10 minutes; "Copy Link" for the simulator / AirDrop).
2. The phone scans it, creates its own static key (Keychain), connects and runs the IK handshake
   with the code inside the encrypted first message.
3. The Mac stores the phone's public key as trusted. Later connections need no code.

### Protocol (v1)

Client → Mac: `hello`, `watch(paneID?)`, `input(paneID, text)`, `key(paneID, key)`, `ping`.
Mac → client: `welcome`, `state(RemoteState)`, `screen(RemoteScreen)`, `error`, `pong`.
`RemoteState` = spaces + panes (agent, activity, topic, folder, branch, attention) — what the
sidebar shows. `RemoteScreen` = the VT text of the visible screen (SGR colors only).

### From anywhere: the relay

On the same Wi-Fi the phone connects directly (Bonjour, then the addresses it knows). Elsewhere
it goes through a relay (`relay/`, a Cloudflare Worker with one Durable Object per Mac), the
pattern Claude Code Remote Control, Happy, Remodex and iTerm2's companion use. The relay only
splices two WebSockets; the Noise IK channel runs end to end inside, one frame per binary message.

- **Room:** the Mac keeps a secret (`Remote/relay.json`); its room is
  `sha256("arcty-room:" + secret)`. Opening `/v1/mac` needs the secret, so only that Mac can
  hold its room.
- **Who may knock:** each paired phone has its own token; the Mac sends the relay the token
  hashes (`{"allow": […]}`) and drops a phone's token when it is removed. A pairing code comes
  with a one-time token in the QR (`r`, `rm`, `rt`), so pairing works from anywhere too.
- **Session:** a phone opens `/v1/phone`; the relay tells the Mac `{"incoming": sid}`, the Mac
  opens `/v1/accept` for it, the phone gets `"ready"` and starts the handshake.
- **Learning it:** the Mac's `ServerHello` carries its current addresses and the phone's relay
  address; the phone stores both, so it keeps working after the Mac changes networks.
- **Cost:** hibernation keeps an idle Mac's socket free (keepalive pings are auto-answered);
  traffic is billed per message. The free plan's daily caps fit personal use.
- **Whose relay:** each user's own. Arcty ships no relay address; Settings › iPhone links to a
  Deploy to Cloudflare button for `relay/`, and `ALLOWED_ROOMS` can limit a relay to its
  owner's Macs.
- **What the relay sees:** IPs, timing, sizes, room and token hashes. Not content, not keys;
  it can't pose as either side, only refuse service.
- Settings › iPhone › Connect from anywhere: Tailscale (no setup in Arcty: the Mac's tailnet
  address is among the hosts the phone tries; the row shows whether it's up, or links to
  Tailscale), and Your own relay (on by default, needs a Relay address; Set Up on Cloudflare…).

## Milestones

- [x] **M1 RemoteKit** — Noise IK + transport, framing, messages, pairing link; unit tests
      (round trip, tamper, wrong key, replay).
- [x] **M2 Mac server** — `RemoteServer` (listener, Bonjour, trusted devices, state push, screen
      polling, input); Settings › iPhone (toggle, QR, paired devices); dev test client.
- [x] **M3 iOS app** (camera scanning still to be tried on a real iPhone) — XcodeGen project in `iOS/`; pair (scan / paste / demo), Mac list with
      Bonjour discovery and reconnect; agent list ("Needs you" first, by space); pane view with
      ANSI screen, detected choices (`1. Yes`, `Allow once`…), key bar (Esc ⇥ ↑ ↓ ^C ⏎),
      composer; demo mode for App Review.
- [x] **Tabs and chat** (protocol 1 additions, announced in `ServerHello.features` so old and
      new versions mix): the phone opens a tab with an agent or a shell (`newTab`, in the folder
      ⌘T would use) and closes tabs like ⌘W (`closeTab`, restorable with ⇧⌘T). Claude Code and
      Codex panes open as a chat (`watchChat`): the Mac reads the end of the agent's own
      transcript (`AgentTranscript`, read-only) when it changes. Claude Code panes find their
      conversation exactly through `~/.claude/sessions/<pid>.json`; Codex is matched by folder
      (`ConversationKeeper`). Thinking, tool output, injected context and compaction summaries
      are left out. Replies, menus and Stop (Esc) still
      go to the terminal, so the agent and its permissions are the same either way.
- [x] **Local alerts and badge** (`Notifier`, no push service): when a pane starts needing you
      or finishes while the app isn't in front, a local notification (tap opens the pane); the
      app icon's badge counts panes that need you. Heard while connected: in front, ~25 s after
      leaving (background task), and in `BGAppRefreshTask` checks when iOS grants them.
- [ ] **M4 Push** (deferred; protocol leaves room: hellos are Codable, a later optional
      `pushToken` field stays compatible with v1) — when the app isn't open. Needs an APNs key, which can't ship inside the Mac
      app: a tiny relay (e.g. Cloudflare Worker) holds it; payloads are end-to-end encrypted and
      decrypted by a Notification Service Extension, so the relay sees nothing.
- [ ] **M5 Release** — icon, screenshots, privacy policy ("no data collected"), review notes,
      TestFlight → App Store.

## iOS app

```
cd iOS && xcodegen          # writes ArctyRemote.xcodeproj (not committed)
open ArctyRemote.xcodeproj  # pick an iPhone and Run
```

Signing lives in `Config/Signing.xcconfig` (App Store bundle ID `dev.arcty.remote`). Put your team
in `Config/Local.xcconfig` (gitignored). A free Personal Team works on your own iPhone for 7 days
at a time; give it a different bundle ID (`dev.arcty.remote.dev`) so the real one stays free for
the paid account. First install: enable Developer Mode on the phone, then trust the developer in
Settings › General › VPN & Device Management.

Languages: English and Simplified Chinese, in `ArctyRemote/Resources/Localizable.xcstrings`
(and `InfoPlist.xcstrings` for permission prompts). Text built in code goes through
`String(localized:)`; after adding a string, build and add its zh-Hans entry. Mac UI names quoted
in iOS text (Settings › iPhone, Show Pairing Code) stay English, since the Mac app is English.
Check with `xcrun simctl launch <device> dev.arcty.remote.dev -AppleLanguages "(zh-Hans)"`.

Simulator hooks (DEBUG builds, pass with `SIMCTL_CHILD_` prefix to `xcrun simctl launch`):
`ARCTY_DEMO=1`, `ARCTY_PAIR_LINK=<arcty://pair…>`, `ARCTY_OPEN_PANE=<paneID>`, `ARCTY_DEBUG_PICK=<n>`,
`ARCTY_DEBUG_INPUT=<text>` (typed into the open pane), `ARCTY_DEBUG_NEW_TAB=1`, `ARCTY_DEBUG_SHOW_SETTINGS=1`.

## Testing without a phone

```
swift build --package-path RemoteKit --product arcty-remote
open --env ARCTY_PROFILE=dev --env ARCTY_DEBUG_REMOTE_LINK=/tmp/link.txt build/Arcty.app
R=RemoteKit/.build/debug/arcty-remote
$R --profile /tmp/phone.json pair "$(cat /tmp/link.txt)"
$R --profile /tmp/phone.json state            # panes, agents, activity
$R --profile /tmp/phone.json screen <paneID>  # what the phone would show
$R --profile /tmp/phone.json key <paneID> enter
$R --profile /tmp/phone.json new <spaceID|-> <agent|->  # open a tab (- = current space / a shell)
$R --profile /tmp/phone.json close <tabID>
$R --profile /tmp/phone.json chat <paneID>    # the conversation as the phone's chat shows it
```

The dev profile listens on 47822, the everyday app on 47821.

Relay, locally: `cd relay && npm install && npx wrangler dev --port 8787`, launch the dev
profile with `--env ARCTY_DEBUG_SETTINGS=remoteRelayURL=http://127.0.0.1:8787` once (it is
saved), pair, then `ARCTY_REMOTE_VIA=relay $R …` skips direct addresses.

## Decisions

- Name "Arcty" (display) / "Arcty Remote" (product), bundle ID `dev.arcty.remote`. Developer
  Program enrollment is still to come; until then, Personal Team builds as above.
- Agent logos: kept for now, revisit before submission (guideline 5.2). The fallback is neutral
  tiles + names on iOS.
- Push (M4): deferred.
- Export compliance: `ITSAppUsesNonExemptEncryption = NO`. All cryptography is Apple's CryptoKit
  (X25519, ChaCha20-Poly1305, SHA-256/HMAC), standard algorithms used only to authenticate and
  protect the user's own data between their own devices; mass-market and open source. This is
  an engineering judgment, not legal advice: if App Review asks, answer the questionnaire to
  match (uses encryption: yes; only Apple OS-provided / exempt).
