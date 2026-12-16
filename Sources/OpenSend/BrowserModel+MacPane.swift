import AppKit
import DeviceKit

/// Finder's own commands for the Mac pane: the File menu and its shortcuts act
/// on whichever side was clicked last.
extension BrowserModel {
    var macPaneActive: Bool { activePane == .mac && showMacPane }

    /// Something is selected on the side the menus act on.
    var hasActiveSelection: Bool {
        macPaneActive ? !macPane.selection.isEmpty : (state == .connected && !selection.isEmpty)
    }

    private var macSelection: [URL] { macPane.visibleItems.map(\.url).filter { macPane.selection.contains($0) } }

    func openActiveSelection() {
        if macPaneActive {
            for url in macSelection {
                if let item = macPane.items.first(where: { $0.url == url }), item.isFolder, macSelection.count == 1 {
                    macPane.go(to: url)
                } else {
                    NSWorkspace.shared.open(url)
                }
            }
        } else {
            openSelection()
        }
    }

    /// ⌘⌫: Mac items go to the Trash (⌘Z puts them back); phone items ask first,
    /// since the phone has no Trash.
    func deleteActiveSelection() {
        guard macPaneActive else { deleteSelection(); return }
        let urls = macSelection
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.recycle(urls) { [weak self] trashed, error in
            if let error { self?.show(error) }
            guard !trashed.isEmpty else { return }
            let undo = NSApp.keyWindow?.undoManager
            undo?.registerUndo(withTarget: self ?? BrowserModel()) { _ in
                for (original, inTrash) in trashed { try? FileManager.default.moveItem(at: inTrash, to: original) }
            }
            undo?.setActionName(trashed.count == 1 ? "Move to Trash" : "Move \(trashed.count) Items to Trash")
            self?.macPane.selection = []
        }
    }

    /// ⌘D on the Mac pane: "name copy", like Finder.
    func duplicateActiveSelection() {
        guard macPaneActive else { return }
        do {
            let copies = try MacCopy.paste(macSelection, into: macPane.folder, move: false)
            macPane.reload()
            macPane.selection = Set(copies)
            let undo = NSApp.keyWindow?.undoManager
            undo?.registerUndo(withTarget: self) { _ in
                for url in copies { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) }
            }
            undo?.setActionName("Duplicate")
        } catch { show(error) }
    }

    func newFolderInActivePane() {
        guard macPaneActive else { newFolder(); return }
        let names = Set(macPane.items.map(\.name))
        let name = DevicePath.uniqueName(for: "untitled folder", existing: names)
        let url = macPane.folder.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            macPane.reload()
            macPane.selection = [url]
            renameMacItem(url)
        } catch { show(error) }
    }

    func renameActiveSelection() {
        if macPaneActive, let url = macSelection.first, macSelection.count == 1 { renameMacItem(url) } else { beginRename() }
    }

    /// Asks for a new name and renames the Mac file (⌘Z renames it back).
    func renameMacItem(_ url: URL) {
        let alert = NSAlert()
        alert.messageText = "Rename “\(url.lastPathComponent)”"
        let field = NSTextField(string: url.lastPathComponent)
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        // Select the name without the extension, as Finder does.
        DispatchQueue.main.async {
            let stem = (url.lastPathComponent as NSString).deletingPathExtension
            field.currentEditor()?.selectedRange = NSRange(location: 0, length: (stem as NSString).length)
        }
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name != url.lastPathComponent else { return }
        guard !name.contains("/"), !name.hasPrefix(".") || name.count > 1 else {
            alert.messageText = "The name “\(name)” can’t be used."
            return
        }
        let target = url.deletingLastPathComponent().appendingPathComponent(name)
        do {
            try FileManager.default.moveItem(at: url, to: target)
            macPane.reload()
            macPane.selection = [target]
            NSApp.keyWindow?.undoManager?.registerUndo(withTarget: self) { _ in
                try? FileManager.default.moveItem(at: target, to: url)
            }
            NSApp.keyWindow?.undoManager?.setActionName("Rename")
        } catch { show(error) }
    }

    func showActiveSelectionInFinder() {
        if macPaneActive { NSWorkspace.shared.activateFileViewerSelecting(macSelection) }
    }

    func quickLookActive() { quickLook.toggle() }
}
