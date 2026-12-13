# TeleOrca

An iOS chat app for the bots in Orca, built from Telecmux.

Open it and you see your Mac's Orca bots like contacts in a messaging app:
who said what last, who is working, who needs you. Tap one to talk to it.

| Bots | Chat | A question | Worktrees |
|---|---|---|---|
| ![](docs/teleorca/01-bots.png) | ![](docs/teleorca/02-chat.png) | ![](docs/teleorca/03-question.png) | ![](docs/teleorca/04-worktrees.png) |

The bots, pictures and conversations shown here are invented.

## What it does

- Lists the Mac's Orca bots with last message, time and state (Working, Needs you)
- Opens a bot's Home Chat; a bot with several chats gets a chat switcher
- Shows messages as bubbles with Markdown (lists, tables, code). Tool calls and
  mail between agents fold into one line each
- Shows each bot's Orca picture, fetched from the Mac and cached on the phone
- Answers the questions a bot stops on: single and multiple choice, several
  questions in one card, or your own words. Approvals show the whole action
  first and offer a one-time allow or deny
- Works away from home: give a Mac a second address, such as its Tailscale name,
  and the app uses whichever answers
- Says in plain words why a connection failed and what to try
- Sends text as the owner, typed or by voice. A message to a busy bot is queued;
  hold the send button to put it into the running turn instead
- Keeps worktrees, terminals and other agents' chats behind the folder button.
  Terminals show the rendered screen with a plain text input
- Still supports cmux: pick "cmux" as the app when adding a Mac

It runs the Orca CLI on the Mac over SSH. There is no server in between.

## Limits

These come from what Orca offers (checked with 1.4.301):

- Approvals can only be denied, not allowed, when the app cannot be sure it
  shows the complete action: Orca cut the text, or the card does not name the
  tool. "Always allow" is never offered.
- Questions on a bot's items ("Needs you" in the item list) can only be
  answered in Orca. Orca accepts those from its own app and paired phones only.
- A mascot's outfit is not drawn.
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

### Away from home

Edit the Mac in the app (swipe it in the list) and fill in **Second address**
with its [Tailscale](https://tailscale.com) name or 100.x address. Port, user
name and key are shared by both. The first address gets a head start of one
second, then both are tried and the first to log in is used. After a network
change the app checks the connection and, if it is dead, tries both again. The
bot list shows at the bottom which address is in use.

The Mac's SSH host key belongs to the Mac, not to an address. The app stores it
in the phone's Keychain the first time the first address logs in, and from then
on logs in only to a computer with that key. An address with a different key is
never used: the app shows both fingerprints and asks. A second address cannot
introduce a key by itself, so connect once at home first, or compare the
fingerprint with `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` on the Mac.

Tailscale is a VPN to iOS, and iOS runs one VPN at a time: a proxy app on the
phone has to be off meanwhile. A proxy with a TUN mode on the Mac must leave
`100.64.0.0/10` and `fd7a:115c:a1e0::/48` to Tailscale.

## Orca commands used

| Screen | Command |
|---|---|
| Bot list | `orca bot list`, `orca worktree ps`, `orca agent list` (one SSH call) |
| Chat switcher | `orca bot chats --bot <name>` |
| History | `orca agent read <id> --limit <n>` |
| Send | `orca agent send <id> --text <text>` (`--now` for the running turn) |
| Worktrees | `orca worktree ps`, `orca terminal list`, `orca agent list` |
| Terminal | `orca terminal read --screen`, `orca terminal send --enter` |

### The internal part

Pictures and card answers have no `orca` command. For these two the app pipes
[`orca-bridge.js`](Telecmux/Telecmux/Resources/orca-bridge.js) to Orca's own
bundled Node over SSH. It loads the client module the `orca` command uses and
calls the running app with the same access as that command:

| For | Orca interface |
|---|---|
| Reading open cards | `agentSession.history`, `agentSession.item` |
| Answering | `agentSession.respondToQuestion`, `agentSession.respondToApproval` |
| Pictures | `~/.orca/bots/*/bot.json`, mascot files inside Orca.app, `bots.avatar.read` for uploads |

This is undocumented and **an Orca update can break it**. Then cards fall back
to "Answer this one in Orca on the Mac" with the Orca version in small print,
and bots show their initial or the cached picture. Chatting does not depend on
it. An answer names the card, its revision and the session state the owner saw,
leaves only on a tap, and is never repeated: after a lost connection the app
reads the card again and says what happened. Pairing as a phone
(`orca pair --mobile`) was not used, because it makes Orca listen on the local
network.

A chat's id in `bot chats` is its Orca session id, so the `agent` commands work
on it, also when the agent's process is not running.

## Architecture

| Concern | Choice |
|---|---|
| Language | Swift / SwiftUI |
| SSH | [Citadel](https://github.com/orlandos-nl/Citadel), one connection per Mac, one or two addresses |
| Chats | `ChatBackend`, implemented by `OrcaBackend` |
| Terminals | `RemoteBackend`, implemented by `OrcaBackend` and `CmuxBackend` |
| Persistence | JSON in the iCloud container `iCloud.com.telecmux.teleorca`, local fallback |
| Keys | iOS Keychain, the private keys and each Mac's host key |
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
