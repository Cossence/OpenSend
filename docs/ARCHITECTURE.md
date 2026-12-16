# Architecture

**Goal:** a Mac app for moving files between a Mac and an Android phone over
USB that looks and behaves like a native Mac app, the way Finder does, rather
than a web page in a window. It is inspired by
[OpenMTP](https://github.com/ganeshrvel/openmtp) and reuses OpenMTP's proven
Go engine ("kalam") for the USB/MTP protocol.

## Stack

| Layer | Choice | Why |
| --- | --- | --- |
| Interface | SwiftUI, with AppKit where SwiftUI falls short | Real Mac controls: sidebar, toolbar, tables, menus, Quick Look, drag and drop, and Liquid Glass automatically on macOS 26 |
| Device layer | `DeviceKit`, a Swift library | One Swift interface the interface talks to; a demo device lets the app run without a phone |
| MTP engine | OpenMTP's Go engine as `kalam.dylib` | Years of device testing, files over 4 GB, SD cards |
| Build | Swift Package Manager plus `scripts/build-app.sh` | No extra tools; produces a universal `.app` for Intel and Apple Silicon |

Minimum macOS: **14 Sonoma**. Liquid Glass appears automatically on macOS 26.

## Native behaviour checklist

The rule: if Finder does it, we do it the same way, with the same shortcut.

| Finder behaviour | How |
| --- | --- |
| Sidebar with the device and its storages (Internal, SD card) plus Mac locations | `NavigationSplitView` sidebar, the native source-list style |
| Icon, List and Column views (⌘1, ⌘2, ⌘3) | Toolbar view picker plus View menu |
| Icon-size slider | Bottom status bar, as in Finder's icon view |
| Sortable list columns: Name, Date Modified, Size, Kind | `Table` (native `NSTableView`) |
| Space for Quick Look, with arrow keys to step through files | `QLPreviewPanel`, fed files downloaded to a local cache |
| Back/forward (⌘[ ⌘]), enclosing folder (⌘↑), open (⌘↓ / double-click) | Navigation history in the window model |
| Path bar and item count, plus free space in the status bar | Bottom bar like Finder's |
| Search the current folder (⌘F) | `.searchable` in the toolbar |
| Right-click menus: Open, Quick Look, Copy to Mac, Rename, Delete, New Folder, Get Info | `contextMenu` plus the menu bar |
| Rename with Return; New Folder ⇧⌘N; Delete ⌘⌫ | Same shortcuts as Finder |
| Drag files to Finder or the Desktop, and drag in from Finder | File promises out, URL drops in |
| Copy progress without blocking the window | Progress popover in the toolbar, like Safari downloads |
| Thumbnails for photos and videos | `QLThumbnailGenerator` on cached files |
| Dark mode, accent colour, text size, VoiceOver | Free with native controls |

## Device layer

```
SwiftUI windows ──▶ BrowserModel ──▶ DeviceKit.DeviceService ──┬─▶ DemoDevice (sample files, no phone needed)
                                                               └─▶ KalamDevice ──dlopen──▶ kalam.dylib (Go) ──libusb──▶ phone
```

`kalam.dylib` is loaded at runtime with `dlopen`, so the Swift app builds and
runs without Go installed. `scripts/build-engine.sh` builds the engine for
`arm64` and `x86_64` and merges the two with `lipo`.

## Scope

- **Version 1:** Android phones and tablets, plus other MTP devices.
- **Later:** iPhone photos and videos through Apple's ImageCaptureCore.

## Known risks

1. **macOS can claim the phone first.** Image Capture, Photos and Preview
   (`ptpcamerad`) can take the USB connection. The app detects this and says
   which app to quit.
2. **Signing.** Without a Developer ID and notarization, macOS blocks the first
   launch until the user allows it. See [RELEASING.md](RELEASING.md).
3. **Licences.** OpenMTP is MIT; its engine uses `go-mtpx` and `go-mtpfs`
   (BSD) and libusb (LGPL, built from source by scripts/build-engine.sh and linked into kalam.dylib; the full source and build script are public, so it can be rebuilt or replaced). We keep their notices and
   credit OpenMTP in the README.
