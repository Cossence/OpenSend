import AppKit
import DeviceKit
import Quartz

/// Drives the system Quick Look panel: Space to open and close, arrow keys to
/// step through the files in the folder, just as in Finder.
///
/// Files are fetched from the phone into the cache on demand; the panel shows
/// its spinner until the file arrives.
@MainActor
final class QuickLookController: NSResponder, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    weak var model: BrowserModel?
    private var items: [DeviceItem] = []
    /// Set when previewing Mac files from the Mac pane instead.
    private var macURLs: [URL]? = nil
    private var previews: [DeviceItem.ID: PreviewItem] = [:]
    private weak var window: NSWindow?

    /// Puts the controller in the window's responder chain so the panel finds it.
    func attach(to window: NSWindow) {
        guard self.window !== window else { return }
        self.window = window
        nextResponder = window.nextResponder
        window.nextResponder = self
    }

    var isVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    func toggle() {
        if isVisible { close() } else { open() }
    }

    func open() {
        guard let model else { return }
        if model.macPaneActive {
            let selected = model.macPane.visibleItems.filter { model.macPane.selection.contains($0.url) }.map(\.url)
            guard let first = selected.first else { return }
            let all = model.macPane.visibleItems.filter { !$0.isFolder }.map(\.url)
            macURLs = selected.count > 1 ? selected : (all.contains(first) ? all : selected)
            let panel = QLPreviewPanel.shared()!
            panel.updateController()
            panel.reloadData()
            panel.currentPreviewItemIndex = macURLs?.firstIndex(of: first) ?? 0
            panel.makeKeyAndOrderFront(nil)
            return
        }
        macURLs = nil
        let files = model.visibleItems.filter { !$0.isFolder }
        let selected = model.selectedItems.filter { !$0.isFolder }
        guard let first = selected.first else { return }
        // Several selected: flip through those. One selected: through the folder.
        items = selected.count > 1 ? selected : files
        let panel = QLPreviewPanel.shared()!
        panel.updateController()
        panel.reloadData()
        panel.currentPreviewItemIndex = items.firstIndex(of: first) ?? 0
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        if isVisible { QLPreviewPanel.shared().orderOut(nil) }
    }

    /// Keep the panel showing what's selected when the selection changes.
    func selectionChanged() {
        guard isVisible, let model, let item = model.selectedItems.first(where: { !$0.isFolder }),
              let index = items.firstIndex(of: item) else { return }
        QLPreviewPanel.shared().currentPreviewItemIndex = index
    }

    // MARK: Panel control

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { macURLs?.count ?? items.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        if let macURLs {
            model?.macPane.selection = [macURLs[index]]
            return macURLs[index] as NSURL
        }
        let item = items[index]
        if let existing = previews[item.id] { return existing }
        let preview = PreviewItem(title: item.name)
        previews[item.id] = preview
        // Follow along in the window, like Finder does.
        model?.selection = [item.id]
        Task {
            if let url = try? await model?.localCopy(of: item) {
                preview.url = url
                if QLPreviewPanel.sharedPreviewPanelExists(), panel.currentPreviewItem as? PreviewItem === preview {
                    panel.refreshCurrentPreviewItem()
                }
            }
        }
        return preview
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        // Space closes the panel; let the window see other keys (e.g. up/down).
        if event.type == .keyDown, event.charactersIgnoringModifiers == " " {
            close()
            return true
        }
        return false
    }
}

final class PreviewItem: NSObject, QLPreviewItem {
    var url: URL?
    let title: String
    init(title: String) { self.title = title }
    var previewItemURL: URL? { url }
    var previewItemTitle: String? { title }
}
