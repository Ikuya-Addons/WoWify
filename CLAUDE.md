# WoWify

A music player inside World of Warcraft: Forever, for Spotify and any other Windows media app.
Two deliverables in one repo: a Lua addon and a Go companion that bridges the game's sandbox.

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
songs), and an answer names the file and, for songs, the cell.

Protocol constants (message ids, CRC-8, frame layout) live in `companion/internal/protocol` and
`addon/WoWify/Link/Protocol.lua` and must stay byte-identical; both sides run the same golden
test vectors in CI.

## Layout

```
addon/WoWify/        Lua/XML addon
addon/WoWify_FullPlayer/  the optional, load-on-demand large window (its own addon; needs WoWify)
companion/           Go module: cmd/{wowify-companion,linkcheck,signsums} + internal/{addon,app,applog,art,autostart,capture,config,engine,link,lyrics,media,protocol,secret,spicetify,spicetifycli,spotifyapi,spotifydirect,tray,ui,update,version,wow}
spicetify/           the scripts that run inside Spotify (the extension and the direct adapter, plain JavaScript) and their tests
tests/               headless Lua specs, run against a WoW API stub
tools/               test and lint runners
.github/workflows/   CI and release builds
```

The two `.toc` files of each addon (`WoWify.toc` and `WoWify_Camelot.toc`; `WoWify_FullPlayer.toc`
and `WoWify_FullPlayer_Camelot.toc`) must always list the same files in the same order.

The Full Player reaches the main addon only through the one table the main addon publishes, the
global `WoWify` (`Api.lua`), and checks its `apiVersion` when it loads. Raise that number when a
published module changes in a way the Full Player would notice.

Pure logic belongs in files the headless harness can test: `powershell -NoProfile -File
tools/test.ps1` runs every `tests/*_spec.lua` under Lua 5.1 against a WoW API stub. Anything that
builds real frames has to be checked in a UI simulator or in game.

## Conventions

Lua:
- Every file starts `local addonName, ns = ...`, or `local _, ns = ...` when it never references
  `addonName` (an unused chunk local trips luacheck W211). No globals except the SavedVariables
  (`WoWifyDB`, `WoWifyThemes`, `WoWifyFullPlayerDB`), the published table `WoWify`, the Full
  Player's window frame `WoWifyFullPlayerFrame` (the game closes a window on Escape by its
  global name), the `BINDING_*` strings and the slash command globals (`SLASH_WOWIFY1`,
  `SLASH_WOWIFYFULL1` and their `SlashCmdList` entries).
- Event handlers live in a dispatch table, one named function per event.
- All user-visible text goes through `ns.L[...]` with a complete enUS fallback.
- UI is built from Blizzard templates and atlases first; custom textures only where stock has
  nothing. Theme values are tokens read from `UI/Themes.lua`, never literals in widget code.
- A line meant to be one pixel thick goes through `Widgets.SetHairline`, so it stays a whole
  screen pixel at every UI and player scale.

Go:
- Go 1.26, `GOOS=windows`, `CGO_ENABLED=0`. No native DLL ships with the companion: the only
  non-stdlib native calls are Win32 screen capture (`user32`/`gdi32`) and WinRT for the Windows
  media session, both loaded via `syscall`/`golang.org/x/sys/windows`.
- The companion only ever reads pixels from the WoW window region and writes files under its own
  AddOns folders and `%APPDATA%\WoWify`.
- The default log holds rare events only (start, stop, link, errors). Per-request diagnostic
  lines are opt-in (`-trace`).
- The settings window is a WebView2 page served from embedded assets. It opens no local port and
  loads nothing remote. No DLL ships.
- The companion opens two listeners and no others, both on `127.0.0.1` only. The optional
  Spicetify link is origin-checked, paired, and off until the user turns it on. The Spotify
  sign-in listener (port 47620) is open only while the user is signing in: it accepts the one
  reply that carries that attempt's one-time code, then closes, and closes by itself after
  five minutes.
- `spicetify/wowify.js` (the extension) and `spicetify/wowify-direct.js` (the direct adapter)
  are the sources; the companion embeds copies that `tools/sync-extension.ps1` refreshes and Go
  tests compare.
- The companion reaches Spotify in one of three modes, picked by the player on the Spotify
  page, never more than one at a time: Native (the direct connection, the default, which does
  nothing until the player clicks Connect once), Spicetify (the extension) and Spotify Dev App
  (the player's own Spotify account). Whatever belongs to the other two modes is off: no
  listener, no `spicetify.exe`, no request to Spotify. The Windows media session works in
  every mode.
- The direct Spotify connection (Native mode, off until the player clicks Connect): the companion starts the
  player's own Spotify desktop app by its full path with fixed arguments and two private pipes
  it created, and runs its two embedded scripts in Spotify's page through those pipes. It opens
  no port for this and connects to none, so no other program can use the connection. It closes
  Spotify only to start it again this way (when the companion starts, on the player's Reopen
  click, or under the automatic-reopen setting while nothing is playing). A Spotify it started
  closes when the connection ends: when the companion quits, when a start fails, or when the
  player turns the connection off or picks another mode, which asks first while it is
  connected (as does a companion update). When the player picks another mode while it is
  connected, the companion starts Spotify once more the ordinary way, with no arguments and no
  pipes. The scripts change no Spotify file. The
  player's Spotify login stays inside Spotify's page: it is never given to the extension, the
  companion, a file or the log. Protocol traffic is logged only under `-trace`, and never
  message bodies.
- Write locations are exactly: the game's `Interface\AddOns\WoWify` (and `Interface\AddOns\WoWify_FullPlayer`, which the companion writes only on the player's click
  on the Full Player row of the Updates page, Update all, or that row's own switch, whoever put
  the folder there, and which Remove deletes), `%APPDATA%\WoWify`, the
  registry value `WoWify` under `HKCU\Software\Microsoft\Windows\CurrentVersion\Run`, and
  during an update the companion's own exe and a `.old` copy beside it. When the user installs
  the optional Spicetify extension, also the one file `wowify.js` in Spicetify's `Extensions`
  folder. When the user connects a Spotify account, also one entry in the Windows Credential
  Manager (`WoWify/spotify-refresh`), which holds the login and is deleted on disconnect. The
  login is never written to a file, the log, the settings window or the game. When the user
  installs, updates or removes Spicetify from the companion, also Spicetify's own two folders
  (`%LOCALAPPDATA%\spicetify` and its user data folder, normally `%APPDATA%\spicetify`).
- The companion runs `spicetify.exe` by its full path with fixed arguments and no shell. It
  changes something only on the user's click or under the automatic-update setting (off by
  default). To show what is installed it also asks an installed Spicetify for its version and
  its extension list, only in Spicetify mode: once when the companion starts, after one of
  its own jobs, when Spicetify's files changed, or when the Spotify page is shown, never on
  a timer. Spicetify, not the companion, changes the
  Spotify app's files. Nothing the
  user typed is ever passed to it, and its output is shown in the window, never logged. A
  Spicetify release is unpacked only after its SHA-256 matches the one GitHub publishes for it.
  The companion does not change `PATH`.
- The companion's own code makes no network request other than anonymous HTTPS to GitHub for
  release lookup and download: its own releases; the latest `spicetify/cli` release, looked
  up only in Spicetify mode, while a Spicetify is installed or the Spotify page is shown; and, when the user
  installs or updates Spicetify from the companion, the `spicetify/cli` and
  `spicetify/marketplace` downloads plus the one `color.ini` file of Marketplace's placeholder
  theme from `raw.githubusercontent.com`. And,
  only while the user has turned on online lyrics (off by
  default), anonymous HTTPS to `lrclib.net` to look up the playing song's lyrics by title,
  artist, album and length. Once the user has connected a Spotify account (off until they do,
  with their own Spotify app's Client ID; no client secret exists), also HTTPS to
  `accounts.spotify.com` and `api.spotify.com` as that user, and to Spotify's image hosts for
  covers without the login. Nothing is asked of Spotify while the game is not linked, or
  while another mode than Spotify Dev App is picked.
- Release contract: tag `vX.Y.Z` (three numbers); assets `wowify-companion.exe`,
  `WoWify-A.B.C.zip` (one top-level `WoWify/` folder, no `linkdata` or `art`),
  `WoWify_FullPlayer-A.B.C.zip` (one top-level `WoWify_FullPlayer/` folder, same version), where
  `A.B.C` is the addon version: the newest tag that changed anything under `addon/`
  (`tools/addon-version.sh`; it equals `X.Y.Z` when the release itself changed `addon/`),
  `wowify-spicetify-X.Y.Z.zip`, `checksums.txt` (`<sha256>  <name>` lines) and `checksums.txt.sig`
  (its Ed25519 signature; the companion installs nothing from a release without a valid one). The
  release build sets `version.Version`, `version.Addon`, `update.Repo` and `update.SigningKey`
  with `-X`. The companion, the WoWify addon and the Full Player addon are each updated by their
  own job. The companion replaces an addon only on the player's click on that part's button
  (or Update all) or under that part's own switch on the Updates page (off by default); a
  companion-only update leaves the installed addons alone. The addon sites (CurseForge, Wago,
  WoWInterface) are updated only by tags that changed `addon/`.

## Commands

```
luacheck addon tests --config .luacheckrc
powershell -NoProfile -File tools/test.ps1
cd companion && go vet ./... && go test ./...
cd companion && golangci-lint run ./...
node --test "spicetify/*.test.js"
cd companion && go build -ldflags "-s -w -H=windowsgui" -o dist/wowify-companion.exe ./cmd/wowify-companion
```

## Releasing

A release is one tag on `main`, nothing else: the tag `vX.Y.Z` starts the "Companion release"
workflow, which tests, builds, signs and publishes the GitHub release (the exe, both addon
archives, the Spicetify archive, the signed checksums and a changelog written from the commit
subjects since the previous tag). Installed companions find it by themselves.

```
git switch main && git pull
git tag v0.1.1          # the next number; three numbers, with the leading v
git push origin v0.1.1  # this one tag only: never --tags, --mirror or other refs
```

- Tag only a commit that is on `origin/main` with a green CI run. Pick the next number up from
  `git tag --list 'v*' --sort=-v:refname | head -1`; a tag that is not `vX.Y.Z` is refused.
- Nothing in the tree is edited for a release: the build stamps the version into the exe and
  the TOC files. Do not change `## Version:` by hand.
- There is no separate addon tag. The addon version is worked out from the tags
  (`bash tools/addon-version.sh vX.Y.Z` prints it and whether this tag changed `addon/`).
- Commit subjects become the changelog, one bullet each under "Addon" or "Companion": write
  them as plain sentences a player can read.
- The release is created as a draft and published only after every file uploaded, so a failed
  run publishes nothing. Fix the cause on `main`, then move the tag to the fixed commit
  (`git push origin :refs/tags/vX.Y.Z`, tag again, push it). Never move the tag of a release
  that was published: release the next number instead.
- The repository secret `WOWIFY_SIGNING_KEY` must never change: companions already installed
  accept only releases signed with it.
- The addon sites workflow ("Release") is started by hand and is not part of tagging.

## Testing

Changes to `## SavedVariables`, `## Interface` or dependencies in the TOC need a full client
restart, not `/reload`. New files added under `addon/WoWify` or
`addon/WoWify_FullPlayer` also need a restart before the client indexes them.

Never describe something as working in game unless it was actually run in game. State what was
verified and at which level: static checks, headless tests, simulator, or in game.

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
- Write only to the locations listed under the Go conventions. The registry value is the only
  registry write. Running `spicetify.exe` changes the Spotify app only, never
  the game. Network use is anonymous HTTPS to GitHub; when the user opts in to online
  lyrics, to `lrclib.net`; and when the user connects their Spotify account, to Spotify as that
  user; nothing else.

## What not to do

- Do not pull Ace3 or other libraries without a written reason.
- Do not create files in the game's AddOns folder directly; everything goes through `addon/WoWify` and
  `addon/WoWify_FullPlayer`.
