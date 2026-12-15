<p align="center">
  <img src="Resources/AppIcon.png" width="160" alt="AI Code Deck icon">
</p>

# AI Code Deck

A small native macOS app for working with coding-agent sessions. Each tab is a real
terminal running the agent, and every tab resumes its session when the app reopens.
A sidebar lists every session on the Mac so old work can be renamed, marked
completed, archived or deleted.

Today it supports [Claude Code](https://claude.com/claude-code). Tools sit behind a
provider interface, so others (Codex, Gemini) can be added without touching the rest.

Unofficial; not affiliated with or endorsed by Anthropic or any other tool vendor.
Formerly named ClaudeDeck.

## Download

**[Download the latest release](https://github.com/samuele-perrone/ai-code-deck/releases/latest)**
(`AI-Code-Deck-<version>.dmg`), open it and drag AI Code Deck to Applications.

- macOS 14 or later, Apple Silicon or Intel
- Signed and notarised, so it opens without a warning
- Needs [Claude Code](https://claude.com/claude-code) installed and signed in
- Free and open source; it reads only local files and sends nothing anywhere unless you turn on Remote Access, which is encrypted end to end

## Features

- **Tabs that remember.** Each tab is tied to a session and resumes it with
  `claude --resume <id>` on relaunch. A tab starts Claude only when first shown.
  If you `/clear` or `/resume` inside a tab, the tab follows the new session.
- **Sidebar of all sessions**, grouped by project folder, newest first, with search
  and Active / Done / Archived / All filters. Sessions open in a tab are pinned in
  an "Open in tabs" section at the top (Session menu → Show Open Sessions at Top).
- **Clean-up.** Right-click or use the bar under the list: mark completed, archive,
  mark active, rename, reveal in Finder, delete. Multi-select works. Delete moves
  the transcript and its side files to the Trash.
- **Safety.** Sessions running in another terminal show an orange bolt; opening one
  asks first and delete skips them.
- **Links under each session.** The claude.ai Artifacts and Docs a session refers
  to are listed right under its name in the sidebar, newest first: pages Claude
  published, and links you or Claude mentioned. Click one to open it in the
  browser; right-click to copy the link. Long lists show three until expanded.
- **Usage panel.** Replies and tokens for today and the last 7 days, counted from
  the local transcripts (including subagents). This is not the plan-limit
  percentage shown by `/usage`.
- **Drag and drop.** Dropping files or images on a tab types their paths into the
  prompt. Images without a file behind them are saved to
  `~/Library/Caches/AICodeDeck/drops` first.
- **Reorder tabs** by dragging them in the tab bar; the order is kept across restarts.
- **Remote Access** (Settings → Remote Access, off by default, in progress): lets a
  linked iPhone see this Mac's sessions, watch its tabs live and type into them.
  Phones link once by scanning a QR code; every connection is end-to-end encrypted
  (CryptoKit) and only linked phones get past the handshake. A phone connects
  directly on the same network and through the relay otherwise. The iPhone app is
  the next phase.
- **Permissions page** (⌘,) showing which macOS privacy permissions the app holds.

| Shortcut | Action |
| --- | --- |
| ⌘T | New session (choose a folder) |
| ⌘W | Close tab |
| ⌘1 – ⌘9 | Jump to a tab |
| ⌘⇧] / ⌘⇧[ | Next / previous tab |
| ⌘, | Settings |
| Double-click / Return | Open the selected session |
| ⌫ | Delete the selected sessions |

## Requirements

- macOS 14 or later
- Claude Code installed and on your shell `PATH` as `claude`
- To build from source: Xcode (for the Swift toolchain)

## Build, install, test

```
./build.sh      # release build → ~/Applications/AI Code Deck.app, signed
swift test      # unit tests
```

`build.sh` is the development build. It signs with an Apple Development certificate if the keychain has one and
ad hoc otherwise. macOS ties privacy permissions to the signature, so with an ad hoc
signature the permission prompts come back after every rebuild.

Quit the app before rebuilding and reopen it afterwards.

## Releasing to other people

```
./release.sh --local   # dry run: everything except Developer ID signing and notarisation
./release.sh           # the real thing → dist/AI-Code-Deck-<version>.dmg
```

`release.sh` runs the tests, builds for Apple Silicon and Intel, signs with a
Developer ID under the hardened runtime, has Apple notarise the disk image and
staples the result. The version comes from the `VERSION` file.

One-time setup on the Mac that makes releases:

1. A **Developer ID Application** certificate in the login keychain
   (developer.apple.com → Certificates; only the account holder can create it).
   The certificates used for iOS apps do not work for this.
2. Notarisation credentials, using an app-specific password from account.apple.com:
   `xcrun notarytool store-credentials aicodedeck-notary --apple-id <id> --team-id <team> --password <password>`

The release build uses the bundle id in `release.sh` (`BUNDLE_ID`), which differs
from the development build's, so macOS treats the two as separate apps.

The Mac App Store is not an option: it requires the sandbox, which would also
confine the agents the app runs.

## How it works

| File | Role |
| --- | --- |
| `AICodeDeckApp.swift` | App entry, menus, keyboard shortcuts |
| `AppModel.swift` | All app state: sessions, tabs, statuses, names, polling, persistence |
| `Views.swift` | Sidebar, tab bar, terminal pane, usage panel |
| `TerminalTab.swift` | One tab: a terminal view plus its `claude` process |
| `DropTerminalView.swift` | Terminal view subclass adding drag and drop |
| `SessionProvider.swift` | The interface each supported tool implements, and the list of tools |
| `Claude/ClaudeProvider.swift` | Claude Code as a provider |
| `Claude/ClaudeSessionScanner.swift` | Reads Claude session metadata and live-process files |
| `Claude/ClaudeUsageScanner.swift` | Incremental token counting from Claude transcripts |
| `Claude/ClaudeLinkScanner.swift` | Incremental listing of the claude.ai links each session refers to |
| `Permissions.swift` | Settings page for macOS privacy permissions |
| `Models.swift` | Plain data types and file locations |
| `TerminalOutput.swift` | A tab's recent output and live listeners, for remote viewers |
| `Remote/RemoteServer.swift` | Listens for linked phones, links them, serves each connection |
| `Remote/RemoteController.swift` | The Remote Access switch, QR linking, keep-awake |
| `Remote/RemoteStore.swift` | This Mac's remote key (Keychain) and linked phones |
| `Remote/AppModel+Remote.swift` | What a phone sees of the app and may ask it to do |
| `Remote/RemoteSettingsView.swift` | Settings → Remote Access |
| `../RemoteKit/` | Library shared with the iPhone app: link invite, encrypted channel, messages, relay client |
| `relay/` (repo root) | The relay, a Cloudflare Worker that forwards encrypted bytes between Macs and phones |

What it reads from Claude Code (all local, nothing is sent anywhere):

- `~/.claude/projects/<project>/<session-id>.jsonl` — one transcript per session.
  The app picks out the first `cwd`, the last `ai-title` and the last `last-prompt`
  record, and sums `message.usage` on `assistant` records. It also picks out
  claude.ai Artifact links in typed messages, Claude's replies and successful
  Artifact tool calls (with the title given when publishing).
- `~/.claude/sessions/<pid>.json` — one file per running `claude` process, giving its
  current session id and busy/idle status.

What it stores, in `~/Library/Application Support/AICodeDeck/`:

- `state.json` — open tabs, session statuses, custom names (copied over once from
  the old `ClaudeDeck` folder if present)
- `scan-cache.json`, `usage-cache.json` — caches, safe to delete
- `remote.json` — this Mac's remote id and the public keys and names of linked
  phones (only once Remote Access has been switched on). The Mac's private key is
  in the login Keychain as "AI Code Deck remote access key".

Renames and statuses live only in `state.json`; transcripts are never modified.

## The iPhone app

`iOS/` holds the iPhone app (SwiftUI, iOS 17+). It shares `RemoteKit` with the
Mac and uses SwiftTerm for the terminals. Link it by scanning the QR code in
Settings → Remote Access on each Mac (or open the `aicodedeck://link` address
on the phone). It lists every linked Mac with its open tabs and sessions, and
keeps the terminals you open in its own tab strip (drag a tab to reorder).
Terminals keep the Mac's columns and rows; the text is sized to fit the
phone's width, and pinching zooms in.

The paperclip above a terminal sends a photo (library or camera) or a file to
that Mac, up to 25 MB. The Mac saves it in `Uploads/` in its Application
Support folder, deletes it after a week, and pastes its path into the tab as
dropping the file would, so the agent picks it up with your next message.

Each Mac is reached on the local network first (its Bonjour service, then the
addresses from the code); if nothing answers within a second, the relay is
tried too, and the first encrypted handshake to finish wins
(`Sources/RemoteKit/Connector.swift`). Connections close when the app goes to
the background and reopen when it comes back.

```sh
cd iOS && xcodegen generate          # the .xcodeproj is not checked in
xcodebuild -project AICodeDeckPhone.xcodeproj -scheme AICodeDeckPhone \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -skipPackagePluginValidation build
```

To try it without a real Mac session, the test suite can serve a demo Mac with
made-up sessions and tabs, and write its link code to a file:

```sh
PHONE_DEMO=600 PHONE_DEMO_INVITE=/tmp/invite.txt swift test --filter PhoneDemo
```

Debug builds also read `AICODEDECK_LINK`, `AICODEDECK_SHOW`, `AICODEDECK_OPEN`,
`AICODEDECK_NEW` (a folder), `AICODEDECK_ATTACH` and `AICODEDECK_TYPE` from the environment (pass them to the simulator as
`SIMCTL_CHILD_…`) to link, open a tab or session and type without tapping.

## Other Macs and the iPad

The iOS app is universal: on an iPad (or any wide screen) the list sits beside
the terminal. A Mac can also work in another Mac's sessions, say a Mac mini at
home: on the Mac mini turn on Settings → Remote Access (and Keep this Mac
awake), click Show QR Code, then Copy Link; on the other Mac open File → Remote
Macs (⇧⌘R) and paste it. The Remote Macs window lists that Mac's tabs and
sessions, opens them as terminals sized for its own window, and sends dropped
files over. The connection code (`MacConnection`, `LinkedMac`, `RemoteTabRef`)
lives in RemoteKit and is shared by the iOS app and the Mac's
`Remote/RemoteMacs.swift`.

## The relay

`relay/` is a Cloudflare Worker with one Durable Object room per Mac. The Mac keeps
one WebSocket open to its room; each phone opens its own. It forwards bytes that
are already end-to-end encrypted, so it cannot read sessions or keystrokes. The
first Mac to use a room claims it with a token derived from its key; phones need
the relay key from the QR code.

```sh
cd relay && npm install
npm run dev        # local relay on http://127.0.0.1:8787
npm run deploy     # deploys to the Cloudflare account wrangler is logged in to
```

Deployed at `https://aicodedeck-relay.aicodedeck-relay.workers.dev` (the app's
default). Point a build at another relay with
`defaults write local.aicodedeck remoteRelayURL <url>` (an empty string turns the
relay off). The relay tests run against any relay:
`RELAY_URL=http://127.0.0.1:8787 swift test --filter "RelayTests|RemoteServerTests"`.

## Adding a tool

1. Add a type conforming to `SessionProvider` (see `Claude/ClaudeProvider.swift`).
   Only listing sessions, checking one exists, making a new id and the launch
   command are required; live status, usage and side files are optional.
2. Give its `SessionInfo` values `id: key(for: sessionId)` and its own `provider` id.
3. Add it to `Providers.all`.

Session keys are the bare id for Claude and `<provider>:<id>` for everything else.

## Known limitations

- Session links only cover claude.ai Artifacts and Docs. Links that appear only
  in code Claude wrote or in command output are not listed, and links to
  Artifact types (templates) are left out.
- The transcript and live-process formats are not documented interfaces. A Claude
  Code update can break the sidebar or usage panel; the terminal tabs keep working.
- The terminal is [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT). It
  handles Claude Code well but does not match iTerm or Ghostty in every detail.
- The drops cache folder is never cleaned.
- Builds are Apple Silicon only unless built with `--arch arm64 --arch x86_64`.

## Not done yet

- Plan-limit usage (5-hour and weekly percentages).
- Providers for other coding agents (Codex, Gemini). Each needs a look at that
  tool's real session files first. With more than one provider the sidebar also
  needs a tool badge and filter, and "New session" needs to ask which tool.
- A first real release: `release.sh` has only been run in `--local` mode, so the
  Developer ID signing, notarisation and hardened-runtime behaviour are untested.
- In-app updates (Sparkle) and a Homebrew cask.
- A licence file.

## Icon

`scripts/make-icon.sh` draws the icon from `scripts/make-icon.swift` and writes
`Resources/AppIcon.icns`.
