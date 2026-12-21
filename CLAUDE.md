# WoWify

A music player inside World of Warcraft: Forever, for Spotify and any other Windows media app.
This repository holds the game addons. The Go program that bridges the game's sandbox, the
Ikuya Addons Companion, is its own repository, `Ikuya-Addons/ikuya-addons-companion`, and sits beside this
one on disk as `../companion`.

## Target client

WoW: Forever only for v1. Interface `16001`, game type `camelot` (alias `forever`). It is
**mainline-family**, not Classic: `C_Item`, `C_Spell`, `C_GamePad`, Edit Mode exist; the
Classic globals do not. Hard rules that follow from Forever's restrictions:

- Guard `WOW_PROJECT_CAMELOT` before comparing to it. Never write `if iface < 20000`.
- `pcall(frame.RegisterEvent, frame, event)` for every registration.
- Guard every Blizzard frame global with `if Frame then`.
- `ReloadUI()` is protected: tell the user to `/reload`, never offer a button that calls it.
- Never override `PAD*` bindings (`SetOverrideBinding*` with PAD keys taints the interact path).
- Any CVar the addon changes needs an explicit confirmation dialog and must be restored on unlink.
- Budget: < 0.3 ms per frame idle, < 1 ms during a transfer. Prefer `C_Timer` over `OnUpdate`;
  localize hot globals only inside hot paths.
- Flavor-agnostic code: feature detection, one `Compat.lua`, no negative flavor tests. Retail and
  Classic ports are a TOC-and-test task later, not a rewrite.

Verify any WoW API you are not certain of (name, arguments, return order, event payload) against
the client's generated documentation or `https://warcraft.wiki.gg/wiki/API:<Name>` before using
it. Comment any call that could not be verified with `-- UNVERIFIED:`.

## How the two halves talk

There are exactly two channels, and no input channel of any kind:

- **Pixel strip, addon to companion.** The addon draws a row of coloured cells in the bottom-left
  corner of the game window; the companion reads them from the screen.
- **Slot files, companion to addon.** The companion writes small font files into pre-existing
  placeholders under `Interface\AddOns\WoWify\linkdata`; the addon reads them by measuring text.

Cover art rides on the second channel: the companion writes the cover into one of the
pre-existing image files under `Interface\AddOns\WoWify\art` and names that file in the state
message. The game caches a texture until `/reload`, so a file is written at most once per UI load: it holds
one picture (the playing song's cover) or a sheet of up to 16 (rows of lists, search results and
songs), and an answer names the file and the cell (a game before this change gets the file alone
for rows, and the cell is implied by the row's position).

Protocol constants (message ids, CRC-8, frame layout) live in `addon/WoWify/Link/Protocol.lua`
here and in `internal/protocol` in the companion repository, and must stay byte-identical. Both
sides run the same golden test vectors in CI. The Lua specs read them from
`../companion/internal/protocol/testdata/golden.json`, relative to the root of this repository,
so the companion repository must be checked out beside this one, and CI checks it out there. A
protocol change is two commits, one in each repository.

The companion's own guide is `../companion/CLAUDE.md`. Its rules bind inside that repository;
this file binds inside this one.

## Layout

```
addon/WoWify/             Lua/XML addon
addon/WoWify_FullPlayer/  the large window: its own addon folder, load-on-demand, shipped with WoWify
tests/                    headless Lua specs, run against a WoW API stub
logos/                    logos, used by the README
screenshots/              pictures used by the README
tools/                    test.ps1, lint.ps1, build-fullplayer-art.py, release-notes.sh
.github/workflows/        CI and release builds
.luacheckrc
```

The two `.toc` files of each addon (`WoWify.toc` and `WoWify_Camelot.toc`; `WoWify_FullPlayer.toc`
and `WoWify_FullPlayer_Camelot.toc`) must always list the same files in the same order.

The Full Player is a separate addon folder that loads only when its window is first opened. It
is not an optional part: it is in the same download as WoWify, has the same version, and the
companion writes both folders in one step. The Full Player reaches the main addon only through
the one table the main addon publishes, the global `WoWify` (`Api.lua`), and checks its
`apiVersion` when it loads. Raise that number when a published module changes in a way the Full
Player would notice.

Pure logic belongs in files the headless harness can test: `powershell -NoProfile -File
tools/test.ps1` runs every `tests/*_spec.lua` under Lua 5.1 against a WoW API stub. Anything that
builds real frames has to be checked in a UI simulator or in game.

## Conventions

- Every file starts `local addonName, ns = ...`, or `local _, ns = ...` when it never references
  `addonName` (an unused chunk local trips luacheck W211). No globals except the SavedVariables
  (`WoWifyDB`, `WoWifyThemes`, `WoWifyFullPlayerDB`), the published table `WoWify`, the Full
  Player's window frame `WoWifyFullPlayerFrame` and the companion window
  `WoWifyCompanionFrame` (the game closes a window on Escape by its global name), the `BINDING_*` strings and the slash command globals (`SLASH_WOWIFY1`,
  `SLASH_WOWIFYFULL1` and their `SlashCmdList` entries).
- Event handlers live in a dispatch table, one named function per event.
- All user-visible text goes through `ns.L[...]` with a complete enUS fallback.
- UI is built from Blizzard templates and atlases first; custom textures only where stock has
  nothing. Theme values are tokens read from `UI/Themes.lua`, never literals in widget code.
- A line meant to be one pixel thick goes through `Widgets.SetHairline`, so it stays a whole
  screen pixel at every UI and player scale.

## Commands

Run from the root of this repository:

```
luacheck addon tests --config .luacheckrc
powershell -NoProfile -File tools/test.ps1
```

The specs need `../companion` checked out (see above).

## Testing

Changes to `## SavedVariables`, `## Interface` or dependencies in the TOC need a full client
restart, not `/reload`. New files added under `addon/WoWify` or
`addon/WoWify_FullPlayer` also need a restart before the client indexes them.

Never describe something as working in game unless it was actually run in game. State what was
verified and at which level: static checks, headless tests, simulator, or in game.

## Releasing

A release is one tag on `main`: the tag `vA.B.C` starts this repository's release workflow,
which publishes a GitHub release as a draft and makes it public only after every file uploaded,
so a failed run publishes nothing. Installed companions find it by themselves.

```
git switch main && git pull
git tag v0.1.1          # the next number; three numbers, with the leading v
git push origin v0.1.1  # this one tag only: never --tags, --mirror or other refs
```

- Tag only a commit that is on `origin/main`, after the checks under Commands pass on your
  machine. The checks do not run on every push: the release workflow runs them first and
  publishes nothing unless they pass (they also run on pull requests, and by hand from the
  Actions tab). Pick the next number up from
  `git tag --list 'v*' --sort=-v:refname | head -1`; a tag that is not `vA.B.C` is refused.
- Assets: `WoWify-A.B.C.zip` with two top-level folders, `WoWify/` and `WoWify_FullPlayer/`
  (no `linkdata` or `art` inside `WoWify/`), `checksums.txt` and `checksums.txt.sig`. The addon
  version is the tag. The companion and the addons have separate, unrelated version numbers.
- The companion installs nothing from a release without a valid signed `checksums.txt`
  (`checksums.txt.sig`, Ed25519, one key). The repository secret `COMPANION_SIGNING_KEY` must never
  change, and must never be written down or shown: companions already installed accept only
  releases signed with it. It is the same secret as in the companion repository.
- Nothing in the tree is edited for a release: the build stamps the version. Do not change
  `## Version:` by hand.
- Commit subjects become the changelog, one bullet each: write them as plain sentences a player
  can read.
- Fix a failed run on `main`, then move the tag to the fixed commit
  (`git push origin :refs/tags/vA.B.C`, tag again, push it). Never move the tag of a release
  that was published: release the next number instead.
- If the addon needs a newer companion, release the companion first and say so in the notes.
- After the GitHub release is public, the same archive goes to CurseForge (the "Addon sites"
  workflow and `tools/curseforge-upload.sh`). A version is sent once; a try is repeated only when
  the connection failed before anything was sent. Every
  upload is recorded on the tag's commit as the status `curseforge`. Started by hand, the
  workflow is a dry run unless that box is cleared. If an upload's outcome is unknown, look at
  the CurseForge page before sending anything again.

## Account safety (non-negotiable)

The companion must stay in the "peripheral and overlay" category that streaming software, voice
overlays and other companion apps occupy. Any change that crosses one of these lines is rejected
regardless of what it enables:

- Never inject code into, attach a debugger to, or open a handle to the WoW process beyond what
  `PrintWindow`/`BitBlt` on its window needs. These rules are about the game. The only program
  WoWify ever scripts is the player's own Spotify app, at their request (the Spicetify
  extension, or the direct connection's private pipes); that never touches the game.
- Never read or write WoW process memory, hook game functions, or touch Blizzard DLLs or files
  outside WoWify's own two AddOns folders (`Interface\AddOns\WoWify`, `Interface\AddOns\WoWify_FullPlayer`).
- Never send keyboard or mouse input to the game, and never type into chat.
- Do not add a virtual input device of any kind. Users should never need a driver.
- Never use captured pixels for anything but decoding the addon's own strip (no OCR of game
  state, no bot logic, no automation triggers).
- No multi-client broadcasting of any input, ever.
- Write only to the locations listed in the companion's guide under Write locations. The
  registry value is the only registry write. Running `spicetify.exe` changes the Spotify app
  only, never the game. Network use is anonymous HTTPS to GitHub; when the user opts in to
  online lyrics, to `lrclib.net`; and when the user connects their Spotify account, to Spotify
  as that user; nothing else.

## What not to do

- Do not pull Ace3 or other libraries without a written reason.
- Do not create files in the game's AddOns folder directly; everything goes through `addon/WoWify` and
  `addon/WoWify_FullPlayer`.
