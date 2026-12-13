# CLAUDE.md

## Project Overview

**TeleOrca** (branch `teleorca`, built from Telecmux) is an iOS chat app for
Orca's bots. It connects to a Mac over SSH and calls the Orca CLI
(`/Applications/Orca.app/Contents/Resources/bin/orca ... --json`).

The main screen is the bot list, then a messaging-style chat. Worktrees,
terminals and other agents are secondary. cmux still works for hosts set to
it, through the pane board.

It is **not** a terminal emulator. Do not bring back Claude CLI soft-keys.

## Build & Deploy

```bash
# 1. Check if iPhone is connected
xcrun xctrace list devices 2>&1 | grep -i iphone

# 2a. Connected — build, install, launch
cd Telecmux
DEVICE_ID="<paste from above>"
TEAM_ID="<your Apple Developer Team ID, 10 chars>"
xcodebuild -project Telecmux.xcodeproj -scheme TeleOrca \
  -destination "id=$DEVICE_ID" \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM=$TEAM_ID \
  build
# IMPORTANT: verify the bundle id before installing. A stale DerivedData
# dir from before the com.diwu.telecmux -> com.telecmux.app rename once made
# `Telecmux-*` glob/head -1 grab an old .app and resurrect a deleted bundle.
APP=$(find ~/Library/Developer/Xcode/DerivedData/Telecmux-* -name "TeleOrca.app" -path "*Debug-iphoneos*" | head -1)
defaults read "$APP/Info.plist" CFBundleIdentifier   # must print com.telecmux.teleorca
xcrun devicectl device install app --device $DEVICE_ID "$APP"
xcrun devicectl device process launch --device $DEVICE_ID com.telecmux.teleorca

# 2b. Simulator
xcodebuild -project Telecmux.xcodeproj -scheme TeleOrca \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build
```

## Mac-side prerequisites for SSH transport

Orca hosts (default):

1. System Settings → General → Sharing → **Remote Login** on
2. SSH key in `~/.ssh/authorized_keys`
3. Orca running. Nothing else: the CLI is called by absolute path and works
   from a clean non-interactive SSH env. `scripts/orca-probe.sh user@mac`
   validates it.

cmux hosts (legacy) additionally need:

3. cmux on PATH for non-interactive shell — add to `~/.zshenv`:
   ```sh
   export PATH="/Applications/cmux.app/Contents/Resources/bin:$PATH"
   ```
4. cmux Settings → Automation → **Socket control mode = "Automation mode"**
   (default `cmuxOnly` rejects connections from outside the cmux process tree)

`scripts/cmux-probe.sh ssh user@mac` validates the cmux path.

## Test

```bash
cd Telecmux
xcodebuild test -project Telecmux.xcodeproj -scheme TeleOrca \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

Tests use Swift Testing (`@Test`, `@Suite`, `#expect`). Orca parsing tests
read `TelecmuxTests/Fixtures/` via `#filePath`.

## Key Architecture

- **iOS 17+**, portrait only, dark mode enforced
- **SSH**: Citadel (SwiftNIO SSH), ed25519 / RSA key auth
- **Transport**: short-lived `ssh exec` CLI calls, no PTY. `SSH/HostLink.swift`
  holds one connection per host, reconnects, and never repeats a command.
  Orca replies are `{"id","ok","result"}`; errors are `ok:false` JSON with exit
  1, so commands end in `|| true`.
- **Two addresses**: `SSHConnectionManager.connect` races `Host.addresses`
  (`AddressRace`). The winner is the first login, not the first TCP connect: a
  proxy app accepts connections for addresses it cannot reach. On a network
  change `HostLink.networkChanged` asks the Mac whether the connection lives.
- **Host keys**: one per Mac in the Keychain (`HostKeyStore`, account
  `host-key-<host id>`), not in `Host`. Only the first address may introduce a
  key, only after a login. `HostLink.trust` runs only from a tap.
- **Chats**: `ChatBackend` (`Bots/BotModels.swift`), implemented in
  `Orca/OrcaChats.swift`. The id in `bot chats` is the `orcaSessionId`.
- **Cards and avatars**: `Orca/OrcaBridge.swift` pipes `Resources/orca-bridge.js`
  to Orca's bundled Node over SSH. It uses Orca's internal client module and
  RPC methods (README, "The internal part"). Keep it isolated and fail closed
  with code `unsupported`. Requests travel as base64 JSON, never as shell or
  script text. `CardDesk.reply` runs only from a tap and is never retried.
- **Connection errors**: `SSH/ConnectionProblem.swift` turns an error into
  cause, next step and small print.
- **Terminals**: `RemoteBackend`, implemented by `OrcaBackend` and `CmuxBackend`.
- **History has no ids or times**: `ChatTimeline` aligns each `agent read`
  window with the last one to keep row identity, and retires pending bubbles.
- **Data persistence**: JSON in iCloud Drive container (`teleorca-data.json`),
  local fallback when iCloud unavailable
- **Private keys**: iOS Keychain via `KeychainManager`, never exported
- **Plain-text screen render**: `cmux read-screen` returns ANSI-consumed text,
  so we use a heuristic colorizer (`CmuxScreenHighlighter`) for Claude's
  typical token shapes. Upstream issue:
  https://github.com/manaflow-ai/cmux/issues/4273

## File Layout

```
Telecmux/Telecmux/
├── App/TelecmuxApp.swift        # @main, URL handling
├── Models/                      # Host, Session (saved terminals), AppSettings
├── Storage/                     # DataStore (iCloud + local), KeychainManager
├── SSH/                         # SSHConnectionManager (Citadel), HostLink, HostKey, AddressRace, ConnectionProblem
├── Theme/Icons.swift            # every icon, as Nerd Font code points
├── Bots/                        # bot, chat, card models, AvatarStore, ChatTimeline, Markdown
├── Remote/                      # RemoteBackend, RemoteModels, RemoteController
├── Orca/                        # OrcaCommand, OrcaModels, OrcaBackend, OrcaChats, OrcaBridge
├── Cmux/                        # cmux backend, CmuxScreenHighlighter
├── Voice/                       # voice input
├── Resources/                   # Nerd Font subset, orca-bridge.js
└── Views/                       # HostList, BotList, Chat, PaneBoard, PaneFocus, ...
```

## Conventions

- SwiftUI views use `@Environment` for `DataStore` and `VoiceInputCoordinator`
  (both `@Observable`)
- Models are plain `Codable` structs; `Session` and `Host` hand-write
  `init(from:)` for legacy-field migration
- JSON via `JSONEncoder.telecmux` / `JSONDecoder.telecmux` (ISO 8601 dates)
- Adding new source files: pbxproj must be edited by hand (no SPM package)

- Icons: use `Icon(Icons.name)`. No emoji, no inline glyphs, no SF Symbols.
- The repository is public. Never commit a raw `orca` capture or a screenshot
  of a real Mac: fixtures keep Orca's structure with invented content, and
  screenshots run against `scripts/fake-orca.py`
  (`SIMCTL_CHILD_TELEORCA_CLI=<path>`, debug builds only).
- Never send test messages to a real bot or answer its questions.
- Orca's mascot art belongs to Orca. Never commit or bundle it, and keep it out
  of screenshots.

## Known Gotchas

- `agent send` does not answer a pending question card, it queues behind it;
  no `orca` command answers one, the bridge does.
- Orca 1.4.301 refuses an answer with an old card id or revision but accepts an
  old `expectedRuntimeFence`, so the bridge compares the fence itself.
- Citadel leaves the socket open when a login fails, so each connection has its
  own event loop that is shut down. Citadel also ends a command's output
  normally when the connection is cut; `exec` checks for that.
- Orca cuts an approval's `detail` at 4000 characters.
- Mail from other agents arrives in history with the user role. `AgentMail`
  recognises it by its `──── From: ` header.

- `PRODUCT_NAME` in pbxproj must be `$(TARGET_NAME)`, not empty
- `UILaunchScreen` dict must exist in `Info.plist`
- cmux Socket control mode resets to `cmuxOnly` on some cmux updates;
  `PaneBoardView` shows the fix
