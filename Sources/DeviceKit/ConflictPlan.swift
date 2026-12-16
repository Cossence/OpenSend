import Foundation

/// What to do with a file whose name already exists where it's being copied.
public enum ConflictDecision: Sendable, Equatable {
    case replace, keepBoth, skip
    /// Continue: keep what's already there and copy only what's missing or
    /// incomplete (a folder from an earlier copy that was stopped).
    case merge
}

/// The answer to one "An item named … already exists" question.
public struct ConflictAnswer: Sendable, Equatable {
    /// nil means Stop: copy nothing.
    public var decision: ConflictDecision?
    public var applyToAll: Bool

    public init(_ decision: ConflictDecision?, applyToAll: Bool = false) {
        self.decision = decision
        self.applyToAll = applyToAll
    }
    public static let stop = ConflictAnswer(nil)
}

/// A file being copied, with what's known about the one already there.
public struct ConflictFile: Sendable, Equatable {
    public var name: String
    public var size: Int64?
    public var modified: Date?
    public init(name: String, size: Int64? = nil, modified: Date? = nil) {
        self.name = name
        self.size = size
        self.modified = modified
    }
}

public enum ConflictPlan {
    /// Works out a decision for every clashing name, asking `ask` for each
    /// until the user ticks "Apply to All". Returns nil if they chose Stop.
    ///
    /// - Parameters:
    ///   - names: names being copied, in order.
    ///   - existing: names already at the destination.
    ///   - ask: called with the clashing name and how many clashes are left (including it).
    public static func resolve(names: [String], existing: Set<String>,
                               ask: (_ name: String, _ remaining: Int) -> ConflictAnswer) -> [String: ConflictDecision]? {
        var seen = Set<String>()
        let clashes = names.filter { existing.contains($0) && seen.insert($0).inserted }
        var decisions: [String: ConflictDecision] = [:]
        var forAll: ConflictDecision?
        for (index, name) in clashes.enumerated() {
            if let forAll { decisions[name] = forAll; continue }
            let answer = ask(name, clashes.count - index)
            guard let decision = answer.decision else { return nil }
            decisions[name] = decision
            if answer.applyToAll { forAll = decision }
        }
        return decisions
    }

    /// True when the file at the destination is already the same copy:
    /// same size, and dates within 2 seconds (FAT and MTP round to seconds).
    /// Used by backups, which skip such files without asking.
    public static func isSameFile(_ a: ConflictFile, _ b: ConflictFile) -> Bool {
        guard a.name == b.name, let sa = a.size, let sb = b.size, sa == sb else { return false }
        guard let da = a.modified, let db = b.modified else { return true } // size match is all we have
        return abs(da.timeIntervalSince(db)) <= 2
    }
}
