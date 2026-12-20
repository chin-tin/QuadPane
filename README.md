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

## Build

Requires macOS 12 or later and the Xcode Command Line Tools (`xcode-select --install`).

```bash
./build.sh
```

This produces `build/QuadPane.app` and opens it. Drag it to Applications to install.

The app is ad-hoc signed, not notarized. If you download a build rather than compiling it yourself, macOS will ask you to confirm in System Settings > Privacy & Security before the first launch.

## Permissions

macOS asks separately before an app may read the Desktop, Documents, Downloads, removable disks and network volumes. To answer once instead, turn on Full Disk Access for QuadPane (Settings > Open Full Disk Access Settings…, or System Settings > Privacy & Security > Full Disk Access) and reopen the app.

When you build from source, the app is ad-hoc signed, so macOS treats every rebuild as a new app and forgets these permissions. To keep them, create a self-signed code signing certificate named `QuadPane Dev` in Keychain Access (Certificate Assistant > Create a Certificate, Self-Signed Root, Code Signing). `build.sh` uses it automatically when it exists.

## Adding a language

All interface text is keyed by its English string. To add a language, add a case to `L10n.Language` and a translation table in `Sources/QuadPane/L10n.swift`; anything missing from the table falls back to English.

## License

MIT
