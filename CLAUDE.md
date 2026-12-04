# ClaudeDeck

Native macOS app (SwiftUI + SwiftTerm, Swift package, no Xcode project) that runs
Claude Code sessions in terminal tabs and lists all sessions in a sidebar. See
README.md for features, file roles and the data it reads.

## Commands

- `swift test` — unit tests (scanners, models, shell escaping). Run before committing.
- `./build.sh` — release build, bundles and signs `~/Applications/ClaudeDeck.app`.
- `./scripts/make-icon.sh` — regenerate the icon after editing `scripts/make-icon.swift`.

## Things that will bite

- The developer often runs Claude **inside ClaudeDeck itself**. Never launch a second
  copy of the app to test: it restores the saved tabs and resumes live sessions.
  Check whether it is running with `ps -axo command | grep "[C]laudeDeck"`; `pgrep`
  has given false negatives from inside a tab.
- A rebuild only takes effect after the user quits and reopens the app. Say so.
- There is no screen-recording access from a Claude session, so UI changes cannot be
  verified visually. State what was and was not checked.
- `~/.claude/projects/**/*.jsonl` and `~/.claude/sessions/*.json` are undocumented
  formats. Parse defensively, and look at real files before assuming a field exists.
  Transcripts are large (tens of MB): scan with byte searches and caches, never
  JSON-decode whole files.
- Transcripts contain the user's private work. Read only the metadata fields the app
  needs; never print transcript contents or add them to tests. Tests build their own
  fixtures in a temp directory (`Tests/ClaudeDeckTests/TestSupport.swift`).
- Never modify or delete transcripts except through the user-confirmed delete, which
  moves files to the Trash.
- `PersistedState` is read from older installs: new fields must be optional.

## Conventions

- Scanner functions take the directory as a parameter with the real location as the
  default, so tests can point them at a sandbox.
- All state changes go through `AppModel`; views hold no persistent state.
- Commits to this repo use the GitHub no-reply address (set in local git config on
  the original machine; set it again after cloning elsewhere).
