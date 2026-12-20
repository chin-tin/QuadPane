# QuadPane

<img src="Assets/icon_1024.png" width="128" alt="QuadPane icon">

A multi-pane file manager for macOS. Open up to four folders in a single window and drag files between them. Free and open source.

Version 0.1.0 — early release.

![Four panes and the sidebar](Assets/screenshot-main.jpg)

| Linked panes | Search in subfolders | Quick Look |
|---|---|---|
| ![Chained panes: each pane opens folders in the next](Assets/screenshot-linked.jpg) | ![Search results from subfolders](Assets/screenshot-search.jpg) | ![Quick Look preview of a photo](Assets/screenshot-quicklook.jpg) |

## Features

- Eleven layouts with one to four panes: columns, rows, a 2×2 grid, and one-large-plus-two-small arrangements. Pick one from the toolbar or View > Layout (⌘1–⌘4 for the common ones). The layout and each pane's folder are remembered.
- Three link modes (⌘L to cycle, or use the toolbar):
  - **Independent** — panes do not affect each other.
  - **Paired** — double-click a folder in pane 1 and it opens in pane 2; likewise pane 3 drives pane 4.
  - **Chained** — double-click a folder in any pane and it opens in the next pane.
- Each pane shows its number in a badge. Linked panes share a colour, and arrows on the badge show which pane drives which (`1 ▸` drives, `▸ 2` follows).
  In a pane that drives another, press ⌘↓ to open a folder in place instead.
- Drag and drop between panes: moves within a volume, copies across volumes, Option always copies. Name clashes get a number appended; nothing is overwritten.
- ⌘C / ⌘V to copy files, ⌘X / ⌘V to move them, ⌘⌫ to move to the Trash.
- Rename in place with Return, as in Finder; open with ⌘O or ⌘↓.
- Progress in the toolbar while moving or copying, with a Stop button.
- Undo (⌘Z) and redo (⇧⌘Z) for moves, copies, renames and trashing; undo also covers new folders, new files and archives. Undoing a copy or a new folder moves it to the Trash rather than deleting it.
- Quick Look: press Space on a selection to preview it.
- Live filter in every pane (⌘F): type to narrow the list to matching names, then press Return to search every subfolder.
- Open With, Get Info (⌘I), Compress and Extract Here in the context menu; New File (⌥⌘N); Go to Folder (⇧⌘G).
- Sort by name, size, kind or date by clicking a column header. Type in the list to jump to a name.
- Optional folder size calculation (View > Calculate Folder Sizes).
- Go > Volumes lists connected disks and network shares, with Eject.
- Sidebar with favorite folders and connected volumes (⌥⌘S to show or hide). Click an entry to open it in the active pane, or drop files on it to move or copy them there. Drag a folder between favorites to add it, drag favorites to reorder them, right-click to remove. The sidebar width is remembered.
- Editable path bar (supports `~`), favorite folders (⌘D).
- English and Traditional Chinese interface, switchable in Settings (⌘,) without restarting.
- Panes refresh automatically when a folder changes.

## Download

Get the latest build from the [Releases page](https://github.com/chin-tin/QuadPane/releases): download the zip, unzip it, and drag QuadPane to Applications. It runs on Apple silicon and Intel Macs with macOS 12 or later.

The download is ad-hoc signed and not notarized, so macOS blocks it the first time. Open it once, dismiss the warning, then go to System Settings > Privacy & Security and click Open Anyway. You only need to do this once.

## Build

Requires macOS 12 or later and the Xcode Command Line Tools (`xcode-select --install`).

```bash
./build.sh
```

This produces `build/QuadPane.app` and opens it. Drag it to Applications to install. A build you compile yourself opens without the warning above.

Options: `--no-open` skips launching the app; `--universal` builds for both Apple silicon and Intel, which needs the full Xcode rather than just the command line tools.

Release builds are made by GitHub Actions (`.github/workflows/release.yml`): push a `v*` tag, or run the Release workflow from the Actions tab and give it the tag.

## Permissions

macOS asks separately before an app may read the Desktop, Documents, Downloads, removable disks and network volumes. There are two ways to deal with that.

### Option 1: answer the prompts as they appear

Do nothing. The first time QuadPane opens one of those locations, macOS asks; click Allow. This is the default and needs no setup.

If you build from source, expect the prompts to come back after each rebuild. The app is ad-hoc signed, so macOS treats every build as a new app and forgets what you allowed.

### Option 2: set it up once

This takes about five minutes and stops the prompts for good, including across rebuilds. Do the steps in this order: Full Disk Access is tied to the app's signature, so granting it before the signature is stable means granting it again.

1. **Create a signing certificate.** Open Keychain Access (find it with Spotlight). In the menu bar choose Keychain Access > Certificate Assistant > Create a Certificate, and enter:
   - Name: `QuadPane Dev` (exactly, `build.sh` looks for this name)
   - Identity Type: Self-Signed Root
   - Certificate Type: Code Signing

   Click Create. The certificate lives only in your login keychain and is valid for one year by default.
2. **Rebuild.** Run `./build.sh`. The first time, macOS asks whether `codesign` may use the new key: enter your login password and choose Always Allow. The output should end with `==> Signed with QuadPane Dev`. If that line is missing, the certificate was not found; check its name.
3. **Grant Full Disk Access.** In QuadPane open Settings (⌘,) and click Open Full Disk Access Settings…, or go to System Settings > Privacy & Security > Full Disk Access. Click +, pick `build/QuadPane.app` (or the copy in Applications if you moved it there), and turn the switch on.
4. **Quit and reopen QuadPane.** The permission takes effect on the next launch.

From then on every rebuild is signed with the same certificate and keeps its permissions.

Notes:

- Full Disk Access lets QuadPane read everything your user account can, including Mail, Messages and Safari data. Grant it only to a build you compiled yourself or otherwise trust.
- The certificate is self-signed, so it means nothing on anyone else's Mac. It keeps permissions stable for you; it does not make a build you share open without the usual Gatekeeper warning.
- To undo: turn QuadPane off in the Full Disk Access list, or run `tccutil reset All io.github.quadpane` to clear everything macOS remembers about the app. Delete the certificate in Keychain Access to go back to ad-hoc signing.
- When the certificate expires, create a new one with the same name, rebuild, and grant Full Disk Access again.

## Adding a language

All interface text is keyed by its English string. To add a language, add a case to `L10n.Language` and a translation table in `Sources/QuadPane/L10n.swift`; anything missing from the table falls back to English.

## License

MIT
