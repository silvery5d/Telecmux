# TeleOrca

An iOS chat app for the bots in Orca, built from Telecmux.

Open it and you see your Mac's Orca bots like contacts in a messaging app:
who said what last, who is working, who needs you. Tap one to talk to it.

| Bots | Chat | A question | Worktrees |
|---|---|---|---|
| ![](docs/teleorca/01-bots.png) | ![](docs/teleorca/02-chat.png) | ![](docs/teleorca/03-question.png) | ![](docs/teleorca/04-worktrees.png) |

The bots and conversations in these pictures are invented.

## What it does

- Lists the Mac's Orca bots with last message, time and state (Working, Needs you)
- Opens a bot's Home Chat; a bot with several chats gets a chat switcher
- Shows messages as bubbles with Markdown (lists, tables, code). Tool calls and
  mail between agents fold into one line each
- Sends text as the owner, typed or by voice. A message to a busy bot is queued;
  hold the send button to put it into the running turn instead
- Keeps worktrees, terminals and other agents' chats behind the folder button.
  Terminals show the rendered screen with a plain text input
- Still supports cmux: pick "cmux" as the app when adding a Mac

It runs the Orca CLI on the Mac over SSH. There is no server in between.

## Limits

These come from what the Orca CLI offers (checked with 1.4.301):

- **Question cards cannot be answered from the phone.** The app shows the
  question and "Needs you", but the answer has to be given in Orca. Messages
  sent meanwhile wait until then.
- History is the newest 100 entries of a chat, and carries no times.
- A bot without an open chat is listed but cannot be opened.
- There are no push notifications; the app refreshes while it is open.
- A terminal shows its current screen only, without scrollback.

## Requirements

- iOS 17+
- A Mac with Orca in /Applications, open
- SSH access to that Mac with a key:
  1. System Settings > General > Sharing > **Remote Login** on
  2. The phone's public key in `~/.ssh/authorized_keys`

Orca itself needs no settings. `scripts/orca-probe.sh user@mac` checks the
whole path before you install.

## Orca commands used

| Screen | Command |
|---|---|
| Bot list | `orca bot list`, `orca worktree ps`, `orca agent list` (one SSH call) |
| Chat switcher | `orca bot chats --bot <name>` |
| History | `orca agent read <id> --limit <n>` |
| Send | `orca agent send <id> --text <text>` (`--now` for the running turn) |
| Worktrees | `orca worktree ps`, `orca terminal list`, `orca agent list` |
| Terminal | `orca terminal read --screen`, `orca terminal send --enter` |

A chat's id in `bot chats` is its Orca session id, so the `agent` commands work
on it, also when the agent's process is not running.

## Architecture

| Concern | Choice |
|---|---|
| Language | Swift / SwiftUI |
| SSH | [Citadel](https://github.com/orlandos-nl/Citadel), one connection per Mac |
| Chats | `ChatBackend`, implemented by `OrcaBackend` |
| Terminals | `RemoteBackend`, implemented by `OrcaBackend` and `CmuxBackend` |
| Persistence | JSON in the iCloud container `iCloud.com.telecmux.teleorca`, local fallback |
| Keys | iOS Keychain |
| Icons | Subset of Symbols Nerd Font, named in `Theme/Icons.swift` |

Bundle id `com.telecmux.teleorca` and URL scheme `teleorca://`, so it installs
alongside Telecmux. `spec.md` describes the original cmux design.

## Build

```bash
cd Telecmux
xcodebuild -project Telecmux.xcodeproj -scheme TeleOrca \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build
xcodebuild test -project Telecmux.xcodeproj -scheme TeleOrca \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
```

For device install with your own signing:

```bash
TEAM_ID=<your 10-char Apple Developer Team ID>
DEVICE_ID=$(xcrun xctrace list devices 2>&1 | grep -i iphone | head -1 | grep -oE '\([^)]+\)$' | tr -d '()')

xcodebuild -project Telecmux.xcodeproj -scheme TeleOrca \
  -destination "id=$DEVICE_ID" \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM=$TEAM_ID \
  build
```

The iCloud container `iCloud.com.telecmux.teleorca` must exist for your team
(`-allowProvisioningUpdates` registers it on first signed build).

## Voice input

The mic button next to the message field opens an in-app sheet that uses `SFSpeechRecognizer`
for live, on-device transcription (no API calls, no API keys). Recognition
language follows the device's current locale.

## Credits & Inspiration

TeleOrca builds on Telecmux. Telecmux was
inspired by **[gotoplanb/Hermit](https://github.com/gotoplanb/Hermit)** — an
iOS SSH client built for the tmux + Claude Code workflow. Telecmux is not a
fork; the codebase was written from scratch and the cmux integration,
workspace board, surface-targeted commands, on-device live transcription,
heuristic line classifier, and wrap-unwrapping logic are original work.

If you live in tmux on a remote dev machine and aren't using cmux, Hermit
is probably what you actually want.

Built on:

- [cmux](https://github.com/manaflow-ai/cmux) by manaflow — the terminal
  Telecmux remotes
- [Citadel](https://github.com/orlandos-nl/Citadel) — Swift SSH library
- [SwiftNIO](https://github.com/apple/swift-nio) — networking foundation
- [Nerd Fonts](https://github.com/ryanoasis/nerd-fonts) — icon font (a subset is bundled)
