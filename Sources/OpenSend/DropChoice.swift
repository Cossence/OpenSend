import AppKit
import DeviceKit

/// What dragging between the phone and the Mac does: ask each time (default),
/// always copy, or always move. Set in Settings or with "Don't ask again".
enum DropChoice: String, CaseIterable {
    case ask, copy, move
    static let key = "dropBetweenPhoneAndMac"
    static var current: DropChoice { DropChoice(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .ask }

    var title: String {
        switch self {
        case .ask: "Ask each time"
        case .copy: "Copy"
        case .move: "Move"
        }
    }

    /// true to move, false to copy, nil if cancelled.
    @MainActor static func decide(count: Int, firstName: String, to place: String) -> Bool? {
        switch current {
        case .copy: return false
        case .move: return true
        case .ask: break
        }
        let alert = NSAlert()
        alert.messageText = count == 1 ? "Copy or move “\(firstName)” to “\(place)”?" : "Copy or move \(count) items to “\(place)”?"
        alert.informativeText = "Moving copies first, then removes the originals once each item has arrived complete."
        alert.addButton(withTitle: "Copy")
        alert.addButton(withTitle: "Move")
        alert.addButton(withTitle: "Cancel")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Always do this (change in Settings)"
        let response = alert.runModal()
        let move: Bool
        switch response {
        case .alertFirstButtonReturn: move = false
        case .alertSecondButtonReturn: move = true
        default: return nil
        }
        if alert.suppressionButton?.state == .on {
            UserDefaults.standard.set((move ? DropChoice.move : .copy).rawValue, forKey: key)
        }
        return move
    }
}

extension BrowserModel {
    /// Files dropped on a phone folder. From the Mac: copy or move, as chosen.
    /// From this phone (dragged within OpenSend): moved there, like Finder.
    func dropOnPhone(_ urls: [URL], into folder: String? = nil) {
        guard let location else { return }
        let target = folder ?? location.path
        let own = urls.filter { $0.path.hasPrefix(LocalCache.root.path) }
        if !own.isEmpty {
            // Phone items dragged onto another phone folder: the selection, by name.
            let names = Set(own.map(\.lastPathComponent))
            let items = selectedItems.filter { names.contains($0.name) && $0.parentPath != target }
            if !items.isEmpty { move(items, into: target) }
        }
        let mac = urls.filter { !$0.path.hasPrefix(LocalCache.root.path) }
        guard !mac.isEmpty else { return }
        let place = target == "/" ? deviceName : DevicePath.name(of: target)
        guard let moving = DropChoice.decide(count: mac.count, firstName: mac[0].lastPathComponent, to: place) else { return }
        if moving { moveToPhone(mac, into: target) } else { upload(mac, into: target) }
    }

    /// Phone items dropped on a Mac folder: copy or move, as chosen.
    func dropFromPhone(_ items: [DeviceItem], into folder: URL) {
        guard !items.isEmpty else { return }
        guard let moving = DropChoice.decide(count: items.count, firstName: items[0].name, to: folder.lastPathComponent) else { return }
        if moving { moveToMac(items, destination: folder, confirm: false) } else { copyToMac(items, destination: folder) }
    }
}
