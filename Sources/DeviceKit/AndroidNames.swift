import Foundation

/// Android's shared storage follows FAT naming rules, so some Mac names can't
/// be used there. These turn them into names that can, predictably.
public enum AndroidNames {
    /// Characters Android refuses in file names.
    public static let forbidden: Set<Character> = ["\"", "*", "/", ":", "<", ">", "?", "\\", "|"]
    public static let maxBytes = 255

    /// Why a name can't be used on Android, or nil if it can.
    public static func problem(with name: String) -> String? {
        if name.isEmpty || name == "." || name == ".." { return "That name is reserved." }
        if name.contains(where: { forbidden.contains($0) || isControl($0) }) {
            return "Names on Android can’t contain \" * / : < > ? \\ |"
        }
        if name.hasSuffix(".") || name.hasSuffix(" ") { return "Names on Android can’t end with a dot or a space." }
        if name.utf8.count > maxBytes { return "The name is too long for Android." }
        return nil
    }

    /// A name Android accepts: forbidden characters become "_", trailing dots
    /// and spaces go, it's shortened to 255 bytes keeping the extension, and
    /// it's in the composed Unicode form Android uses (é, not e + ´).
    public static func safe(_ name: String) -> String {
        var result = String(name.precomposedStringWithCanonicalMapping.map { forbidden.contains($0) || isControl($0) ? "_" : $0 })
        while result.hasSuffix(".") || result.hasSuffix(" ") { result.removeLast() }
        if result.isEmpty || result == "." || result == ".." { result = "Untitled" }
        if result.utf8.count > maxBytes {
            let ext = (result as NSString).pathExtension
            let suffix = ext.isEmpty || ext.utf8.count > 20 ? "" : "." + ext
            var stem = suffix.isEmpty ? result : String(result.dropLast(suffix.count))
            // Drop whole characters (never half an emoji) until it fits.
            while (stem + suffix).utf8.count > maxBytes, !stem.isEmpty { stem.removeLast() }
            while stem.hasSuffix(".") || stem.hasSuffix(" ") { stem.removeLast() }
            result = stem + suffix
        }
        return result
    }

    /// Like `safe`, but different from every name in `taken` (compared ignoring
    /// case, as Android's storage does): "a_b.txt", then "a_b 2.txt"…
    public static func safe(_ name: String, unlike taken: Set<String>) -> String {
        let lower = Set(taken.map { $0.lowercased() })
        let base = safe(name)
        guard lower.contains(base.lowercased()) else { return base }
        let ext = (base as NSString).pathExtension
        let stem = ext.isEmpty ? base : String(base.dropLast(ext.count + 1))
        var n = 2
        while true {
            let candidate = safe(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
            if !lower.contains(candidate.lowercased()) { return candidate }
            n += 1
        }
    }

    /// A visible rename, for telling people before copying.
    public struct Rename: Sendable, Equatable {
        public var from: String
        public var to: String
    }

    /// The name each item gets on the phone: the top-level ones by URL, and
    /// anything inside folders by full path (only those that change).
    /// Visible renames are listed separately; Unicode-form-only changes aren't.
    public static func plan(_ urls: [URL], existing: Set<String> = []) -> (topLevel: [URL: String], nested: [String: String], visible: [Rename]) {
        var top: [URL: String] = [:]
        var nested: [String: String] = [:]
        var visible: [Rename] = []
        var takenTop = existing.filter { !urls.map(\.lastPathComponent).contains($0) }
        func note(_ from: String, _ to: String) {
            if from.precomposedStringWithCanonicalMapping != to { visible.append(Rename(from: from, to: to)) }
        }
        for url in urls {
            let name = url.lastPathComponent
            let clean = needsChange(name) ? safe(name, unlike: takenTop) : name
            takenTop.insert(clean)
            top[url] = clean
            if clean != name { note(name, clean) }
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            walk(url, into: &nested, note: note)
        }
        return (top, nested, visible)
    }

    private static func needsChange(_ name: String) -> Bool {
        problem(with: name) != nil || name != name.precomposedStringWithCanonicalMapping
    }

    private static func walk(_ folder: URL, into nested: inout [String: String], note: (String, String) -> Void) {
        guard let children = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        var taken = Set<String>()
        // Names that are fine keep them; cleaned ones must not clash with those.
        for child in children where !needsChange(child.lastPathComponent) { taken.insert(child.lastPathComponent) }
        for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = child.lastPathComponent
            if needsChange(name) {
                let clean = safe(name, unlike: taken)
                taken.insert(clean)
                nested[child.path] = clean
                note(name, clean)
            }
            if (try? child.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                walk(child, into: &nested, note: note)
            }
        }
    }

    private static func isControl(_ c: Character) -> Bool {
        c.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }
}
