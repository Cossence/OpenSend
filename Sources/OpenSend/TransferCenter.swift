import AppKit
import DeviceKit
import Observation
import TipKit
import UserNotifications

@MainActor
@Observable
final class TransferJob: Identifiable {
    enum State: Equatable {
        case waiting
        case running
        case finished
        case failed(String)
        case cancelled
        /// Stopped with Pause: Continue carries on from where it stopped.
        case paused
    }

    let id = UUID()
    let title: String
    let toMac: Bool
    var state: State = .waiting
    var progress: TransferProgress?
    var startedAt: Date?
    /// Stop was pressed: the file in flight finishes first (MTP can't abandon one part-way).
    var stopping = false
    /// Where the copies ended up on the Mac, for "Show in Finder".
    var results: [URL] = []
    fileprivate var task: Task<Void, Never>?
    /// Called once the job ends; true when every file arrived.
    var onFinish: (@MainActor (Bool) -> Void)?
    /// Starts the copy again, skipping files that already arrived intact.
    var retry: (@MainActor () -> Void)?
    /// Saved while the job runs, so it can be offered again if it doesn't finish.
    var resumable: ResumableTask?
    /// A move: the record stays after the copy until the originals are deleted.
    var keepRecordWhenDone = false
    /// The phone this job uses, for Continue after Pause.
    var device: (any DeviceService)?
    /// Pause was pressed (rather than Stop).
    var pausing = false

    init(title: String, toMac: Bool) {
        self.title = title
        self.toMac = toMac
    }

    var isActive: Bool { state == .waiting || state == .running }

    var canRetry: Bool {
        guard retry != nil else { return false }
        switch state {
        case .failed, .cancelled: return true
        default: return false
        }
    }

    /// "1.2 GB of 3.4 GB · 12 of 50 files — About 40 seconds", like Finder's copy window.
    var detail: String {
        switch state {
        case .waiting: return "Waiting…"
        case .cancelled:
            if let p = progress, p.filesDone > 0 { return "Stopped · \(p.filesDone) of \(p.filesTotal) files copied" }
            return "Stopped"
        case .paused:
            if let p = progress, p.filesTotal > 1 { return "Paused · \(p.filesDone) of \(p.filesTotal) files copied" }
            return "Paused"
        case .failed(let message): return message
        case .finished:
            guard let p = progress else { return "Done" }
            return p.filesTotal > 1 ? "\(p.filesTotal) files · \(Formatting.size(p.bytesTotal))" : Formatting.size(p.bytesTotal)
        case .running:
            if stopping {
                let name = progress?.currentFileName ?? ""
                let what = pausing ? "Pausing" : "Stopping"
                return name.isEmpty ? "\(what)…" : "\(what) after “\(name)”…"
            }
            guard let p = progress else { return "Preparing…" }
            let elapsed = Date().timeIntervalSince(startedAt ?? Date())
            var text = TransferMath.describe(p, elapsed: elapsed)
            if elapsed > 2, p.bytesDone > 0 { text += " · \(Formatting.size(Int64(Double(p.bytesDone) / elapsed)))/s" }
            return text
        }
    }

    /// Like Stop, but the job stays in the list with Continue, and is
    /// remembered if OpenSend quits.
    func pause() {
        guard resumable != nil, state == .running || state == .waiting else { cancel(); return }
        pausing = true
        cancel()
        if state == .cancelled { state = .paused }
    }

    var canPause: Bool { resumable != nil && isActive && !stopping }

    func cancel() {
        if state == .running { stopping = true }
        task?.cancel()
        if state == .waiting { state = .cancelled }
    }
}

/// Runs copies one at a time (MTP allows a single transfer) without blocking the window.
@MainActor
@Observable
final class TransferCenter {
    private(set) var jobs: [TransferJob] = []
    /// Unfinished copies, moves and deletes, offered again when the phone reconnects.
    let journal = ResumeJournal()
    /// Finished copies kept in the list (newest first); older ones drop off.
    static let historyLimit = 20

    /// The key a phone's unfinished tasks are saved under.
    static func phoneKey(_ device: any DeviceService) -> String {
        device.info.serialNumber.isEmpty ? device.info.displayName : device.info.serialNumber
    }
    private var tail: Task<Void, Never>?

    var activeJobs: [TransferJob] { jobs.filter(\.isActive) }

    /// Overall progress of everything still running, for the toolbar button.
    var overallFraction: Double? {
        let running = activeJobs.compactMap(\.progress).filter { $0.bytesTotal > 0 }
        guard !running.isEmpty else { return nil }
        let done = running.reduce(0) { $0 + $1.bytesDone }
        let total = running.reduce(0) { $0 + $1.bytesTotal }
        return Double(done) / Double(max(total, 1))
    }

    /// "Copying · 2 waiting".
    var summary: String? {
        let running = jobs.filter { $0.state == .running }.count
        let waiting = jobs.filter { $0.state == .waiting }.count
        guard running + waiting > 0 else { return nil }
        return waiting > 0 ? "Copying · \(waiting) waiting" : "Copying"
    }

    func clearFinished() {
        jobs.removeAll { !$0.isActive }
    }

    /// Continue a paused job: only what's left is copied.
    func continueJob(_ job: TransferJob) {
        guard let task = job.resumable, let device = job.device else { job.retry?(); return }
        jobs.removeAll { $0.id == job.id }
        resume(task, with: device, verb: "Continuing") { done in job.onFinish?(done) }
    }

    /// Whether the Copies list is open (from the toolbar or the corner badge).
    var showingList = false

    func stopAll() {
        // Waiting ones first, so the queue doesn't start them as the running one stops.
        for job in jobs where job.state == .waiting { job.cancel() }
        for job in jobs where job.state == .running { job.cancel() }
    }

    private func enqueue(_ job: TransferJob, _ work: @escaping @MainActor (TransferJob) async throws -> Void) {
        jobs.insert(job, at: 0)
        // Keep the list short: everything in progress, plus the last few finished.
        let finished = jobs.filter { !$0.isActive }
        if finished.count > Self.historyLimit {
            let drop = Set(finished.dropFirst(Self.historyLimit).map(\.id))
            jobs.removeAll { drop.contains($0.id) }
        }
        updateDock()
        if let record = job.resumable {
            journal.add(record)
            // Try Again replaces the old record with the new job's.
            let retry = job.retry
            job.retry = { [journal] in journal.remove(record.id); retry?() }
        }
        let previous = tail
        let task = Task { @MainActor in
            await previous?.value
            guard !Task.isCancelled, job.state == .waiting else { updateDock(); return }
            job.state = .running
            job.startedAt = Date()
            do {
                try await work(job)
                job.state = .finished
                notifyFinished(job)
            } catch is CancellationError {
                job.state = job.pausing ? .paused : .cancelled
            } catch {
                job.state = Task.isCancelled ? (job.pausing ? .paused : .cancelled) : .failed(TransferMath.friendlyMessage(for: error, toMac: job.toMac))
            }
            job.stopping = false
            if let record = job.resumable {
                switch job.state {
                case .paused:
                    journal.update(record.id) { $0.reason = "Paused." }
                case .finished where !job.keepRecordWhenDone, .cancelled:
                    journal.remove(record.id) // done, or stopped on purpose
                case .failed(let message):
                    journal.update(record.id) { $0.reason = message }
                default: break
                }
            }
            updateDock()
            job.onFinish?(job.state == .finished)
        }
        job.task = task
        tail = task
    }

    // MARK: Phone → Mac

    /// - Parameter skipIdentical: skip files already at the destination with the
    ///   same size, without asking (used by Try Again).
    func download(_ items: [DeviceItem], from device: any DeviceService, to destination: URL,
                  skipIdentical: Bool = false, move: Bool = false, resumeID: UUID = UUID(),
                  completion: (@MainActor (Bool) -> Void)? = nil) {
        var items = items
        if skipIdentical {
            items.removeAll { !$0.isFolder && Self.sizeOnMac(destination.appendingPathComponent($0.name)) == $0.size }
            guard !items.isEmpty else { completion?(true); return }
        }
        let original = items
        guard let decisions = ConflictResolver.resolve(names: items.map(\.name), existing: Self.namesOnMac(in: destination),
                                                       folders: Set(items.filter(\.isFolder).map(\.name))) else { return }
        items = items.filter { decisions[$0.name] != .skip }
        // Continue: carry on into what's there, copying only what's missing.
        let continuing = items.filter { decisions[$0.name] == .merge }
        items = items.filter { decisions[$0.name] != .merge }
        if !continuing.isEmpty, let storage = continuing.first?.storageID {
            let task = ResumableTask(kind: .copyToMac, phone: Self.phoneKey(device),
                                     title: Self.title(count: continuing.count, first: continuing[0].name, to: destination.lastPathComponent),
                                     storage: storage, phonePaths: continuing.map(\.path), destination: destination.path)
            resume(task, with: device, verb: "Continuing") { done in if items.isEmpty { completion?(done) } }
        }
        guard !items.isEmpty else { return }
        let job = TransferJob(title: Self.title(count: items.count, first: items[0].name, to: destination.lastPathComponent), toMac: true)
        job.onFinish = completion
        job.retry = { [weak self] in self?.download(original, from: device, to: destination, skipIdentical: true, move: move, resumeID: resumeID, completion: completion) }
        if let storage = items.first?.storageID {
            job.resumable = ResumableTask(id: resumeID, kind: move ? .moveToMac : .copyToMac, phone: Self.phoneKey(device),
                                          title: job.title, storage: storage, phonePaths: items.map(\.path),
                                          destination: destination.path)
            job.keepRecordWhenDone = move
        }
        job.device = device
        enqueue(job) { job in
            try Self.checkSpace(items.reduce(0) { $0 + ($1.isFolder ? 0 : $1.size) }, onMacAt: destination)
            let staging = FileManager.default.temporaryDirectory.appendingPathComponent("OpenSend-\(job.id.uuidString)")
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: staging) }
            var failure: Error?
            for (storage, group) in Dictionary(grouping: items, by: \.storageID) {
                do {
                    try await device.download(group.map(\.path), storage: storage, to: staging) { p in
                        Task { @MainActor in job.progress = p }
                    }
                } catch {
                    failure = error
                    break
                }
            }
            // Move into place, applying Replace / Keep Both. After a failure or
            // Stop, keep the files that arrived whole; Try Again copies the rest.
            var taken = Self.namesOnMac(in: destination)
            for item in items {
                let source = staging.appendingPathComponent(item.name)
                guard FileManager.default.fileExists(atPath: source.path) else { continue }
                if failure != nil, item.isFolder || Self.sizeOnMac(source) != item.size { continue }
                var name = item.name
                if decisions[item.name] == .keepBoth { name = DevicePath.uniqueName(for: name, existing: taken) }
                let target = destination.appendingPathComponent(name)
                if decisions[item.name] == .replace { try? FileManager.default.trashItem(at: target, resultingItemURL: nil) }
                try FileManager.default.moveItem(at: source, to: target)
                taken.insert(name)
                job.results.append(target)
            }
            if let failure { throw failure }
        }
    }

    // MARK: Photo backup

    /// Runs a backup plan as one entry in the copies list.
    func backup(_ plan: PhotoBackup.Plan, from device: any DeviceService, to destination: URL,
                sources: [PhotoBackup.Source] = [], completion: (@MainActor (Bool) -> Void)? = nil) {
        let count = plan.toCopy.count
        let job = TransferJob(title: "Backing up \(count.formatted()) photo\(count == 1 ? "" : "s") and video\(count == 1 ? "" : "s") to “\(destination.lastPathComponent)”", toMac: true)
        job.onFinish = completion
        job.retry = { [weak self] in self?.backupAgain(plan, from: device, to: destination, sources: sources, completion: completion) }
        job.results = [destination]
        if let storage = sources.first?.storageID {
            job.resumable = ResumableTask(kind: .backup, phone: Self.phoneKey(device), title: job.title, storage: storage,
                                          phonePaths: sources.map(\.path), destination: destination.path,
                                          labels: sources.map(\.label))
        }
        job.device = device
        enqueue(job) { job in
            try Self.checkSpace(plan.bytesToCopy, onMacAt: destination)
            try await PhotoBackup.run(plan, device: device, destination: destination) { p in
                Task { @MainActor in job.progress = p }
            }
        }
    }

    /// Copies only the plan's files that still aren't at the destination whole.
    private func backupAgain(_ plan: PhotoBackup.Plan, from device: any DeviceService, to destination: URL,
                             sources: [PhotoBackup.Source] = [], completion: (@MainActor (Bool) -> Void)?) {
        var again = plan
        again.toCopy = plan.toCopy.filter { Self.sizeOnMac(destination.appendingPathComponent($0.relativePath)) != $0.item.size }
        again.bytesToCopy = again.toCopy.reduce(0) { $0 + $1.item.size }
        guard !again.toCopy.isEmpty else { completion?(true); return }
        backup(again, from: device, to: destination, sources: sources, completion: completion)
    }

    // MARK: Mac → Phone

    func upload(_ urls: [URL], with device: any DeviceService, to target: Location,
                skipIdentical: Bool = false, move: Bool = false, resumeID: UUID = UUID(),
                completion: @escaping @MainActor () -> Void) {
        Task {
            // Names Android won't take get cleaned up (asked once, below).
            let naming = AndroidNames.plan(urls)
            func phoneName(_ url: URL) -> String { naming.topLevel[url] ?? url.lastPathComponent }

            // One listing of the destination gives names and sizes.
            var existing: Set<String> = []
            var urls = urls
            do {
                let there = try await device.contents(of: target.path, storage: target.storage)
                existing = Set(there.map(\.name))
                if skipIdentical {
                    let same = TransferMath.alreadyThere(local: urls.map { (phoneName($0), Self.sizeOnMac($0) ?? -1) }, remote: there)
                    urls.removeAll { same.contains(phoneName($0)) }
                }
            } catch {
                let names = urls.map(phoneName)
                let found = (try? await device.exists(names.map { DevicePath.join(target.path, $0) }, storage: target.storage)) ?? []
                existing = Set(found.map { DevicePath.name(of: $0) })
            }
            guard !urls.isEmpty else { completion(); return }
            if !skipIdentical, !naming.visible.isEmpty, !Self.confirmRenames(naming.visible) { return }

            let names = urls.map(phoneName)
            let folderNames = Set(urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }.map(phoneName))
            guard let decisions = ConflictResolver.resolve(names: names, existing: existing, folders: folderNames) else { return }
            let all = urls
            urls = urls.filter { decisions[phoneName($0)] != .skip }
            // Continue: carry on into the folder already on the phone.
            let continuing = urls.filter { decisions[phoneName($0)] == .merge }
            urls = urls.filter { decisions[phoneName($0)] != .merge }
            if !continuing.isEmpty {
                var renames = naming.nested
                for url in continuing where phoneName(url) != url.lastPathComponent { renames[url.path] = phoneName(url) }
                let task = ResumableTask(kind: .copyToPhone, phone: Self.phoneKey(device),
                                         title: Self.title(count: continuing.count, first: phoneName(continuing[0]),
                                                           to: target.path == "/" ? "phone" : DevicePath.name(of: target.path)),
                                         storage: target.storage, macPaths: continuing.map(\.path),
                                         destination: target.path, renames: renames)
                resume(task, with: device, verb: "Continuing") { _ in if urls.isEmpty { completion() } }
            }
            guard !urls.isEmpty else { return }
            // Phone names: cleaned ones, plus new names for Keep Both.
            var renames = naming.nested
            var taken = existing.union(names)
            for url in urls {
                var name = phoneName(url)
                if decisions[name] == .keepBoth {
                    name = DevicePath.uniqueName(for: name, existing: taken)
                    taken.insert(name)
                }
                if name != url.lastPathComponent { renames[url.path] = name }
            }
            let folderName = target.path == "/" ? "phone" : DevicePath.name(of: target.path)
            let job = TransferJob(title: Self.title(count: urls.count, first: phoneName(urls[0]), to: folderName), toMac: false)
            job.retry = { [weak self] in self?.upload(all, with: device, to: target, skipIdentical: true, move: move, resumeID: resumeID, completion: completion) }
            job.resumable = ResumableTask(id: resumeID, kind: move ? .moveToPhone : .copyToPhone, phone: Self.phoneKey(device),
                                          title: job.title, storage: target.storage, macPaths: urls.map(\.path),
                                          destination: target.path, renames: renames)
            job.keepRecordWhenDone = move
            job.device = device
        enqueue(job) { job in
                defer { completion() } // refresh the folder even after Stop or a failure
                let needed = urls.reduce(Int64(0)) { $0 + Self.totalSize($1) }
                if let storage = try? await device.storages().first(where: { $0.id == target.storage }),
                   let short = TransferMath.shortfall(needed: needed, free: storage.freeSpace) {
                    throw DeviceError.other("There isn’t enough space on the phone. Free up \(Formatting.size(short)) and try again.")
                }
                let replaced = urls.filter { decisions[phoneName($0)] == .replace }
                if !replaced.isEmpty {
                    try await device.delete(replaced.map { DevicePath.join(target.path, phoneName($0)) }, storage: target.storage)
                }
                try await device.upload(urls, to: target.path, storage: target.storage, renames: renames) { p in
                    Task { @MainActor in job.progress = p }
                }
            }
        }
    }

    /// "Some names can't be used on Android": shows the new names before copying.
    private static func confirmRenames(_ renames: [AndroidNames.Rename]) -> Bool {
        let alert = NSAlert()
        alert.messageText = renames.count == 1
            ? "“\(renames[0].from)” will be renamed “\(renames[0].to)” on the phone."
            : "\(renames.count) items will be renamed on the phone."
        var lines = renames.prefix(6).map { "\($0.from)  →  \($0.to)" }
        if renames.count > 6 { lines.append("and \(renames.count - 6) more") }
        alert.informativeText = "Android doesn’t allow \" * : < > ? \\ | in names, or names ending with a dot or space.\n\n"
            + (renames.count == 1 ? "" : lines.joined(separator: "\n"))
        alert.addButton(withTitle: "Rename and Copy")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: Carrying on unfinished tasks

    /// Carries on a task saved earlier, doing only what's left. Only called
    /// after the person chose Resume.
    func resume(_ task: ResumableTask, with device: any DeviceService, verb: String = "Resuming",
                completion: @escaping @MainActor (Bool) -> Void) {
        let toMac = [.copyToMac, .moveToMac, .backup].contains(task.kind)
        let job = TransferJob(title: "\(verb): " + task.title, toMac: toMac)
        job.resumable = task
        job.retry = { [weak self] in self?.resume(task, with: device, verb: verb, completion: completion) }
        if toMac { job.results = [URL(fileURLWithPath: task.destination)] }
        job.onFinish = completion
        job.device = device
        enqueue(job) { job in
            _ = try await ResumeRunner.run(task, device: device) { p in
                Task { @MainActor in job.progress = p }
            }
        }
    }

    // MARK: Helpers

    /// Throws a clear error when the Mac doesn't have room.
    static func checkSpace(_ bytes: Int64, onMacAt folder: URL) throws {
        if let short = TransferMath.shortfall(needed: bytes, free: PhotoBackup.freeSpace(at: folder)) {
            throw DeviceError.other("There isn’t enough space on your Mac. Free up \(Formatting.size(short)) and try again.")
        }
    }

    private static func namesOnMac(in folder: URL) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
    }

    /// Size of a file on the Mac, or nil if there's no regular file there.
    static func sizeOnMac(_ url: URL) -> Int64? {
        guard let v = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true else { return nil }
        return Int64(v.fileSize ?? 0)
    }

    /// Size of a file, or everything in a folder.
    private static func totalSize(_ url: URL) -> Int64 {
        if let size = sizeOnMac(url) { return size }
        let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
        var total: Int64 = 0
        while let file = e?.nextObject() as? URL { total += sizeOnMac(file) ?? 0 }
        return total
    }

    private static func title(count: Int, first: String, to folder: String) -> String {
        count == 1 ? "Copying “\(first)” to “\(folder)”" : "Copying \(count) items to “\(folder)”"
    }

    private func updateDock() {
        let active = activeJobs.count
        NSApp?.dockTile.badgeLabel = active > 0 ? String(active) : nil
    }

    private func notifyFinished(_ job: TransferJob) {
        // A big copy to the Mac: worth mentioning faster copies over adb, if possible.
        if job.toMac, (job.progress?.bytesTotal ?? 0) > 500_000_000, !FastCopies.isOn, ADBBridge.findExecutable() != nil {
            FeatureTips.bigCopyCouldBeFaster = true
        }
        // Only when the app is in the background, as Finder does for long copies.
        guard NSApp?.isActive == false, Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "Copy finished"
            content.body = job.title.replacingOccurrences(of: "Copying", with: "Copied").replacingOccurrences(of: "Backing up", with: "Backed up")
            center.add(UNNotificationRequest(identifier: job.id.uuidString, content: content, trigger: nil))
        }
    }
}

/// Finder's "An item named … already exists" dialog, with Skip and Apply to All.
@MainActor
enum ConflictResolver {
    typealias Decision = ConflictDecision

    /// Returns a decision for each clashing name, or nil if the user chose Stop.
    static func resolve(names: [String], existing: Set<String>, folders: Set<String> = []) -> [String: Decision]? {
        ConflictPlan.resolve(names: names, existing: existing) { name, remaining in
            let alert = NSAlert()
            alert.alertStyle = .warning
            if folders.contains(name) {
                // Most likely an earlier copy of this folder that was stopped.
                alert.messageText = "A folder named “\(name)” is already here. Continue copying into it?"
                alert.informativeText = "Continue copies only the files that are missing or incomplete, and keeps the rest."
                    + (remaining > 1 ? "\n\n\(remaining) items have names that already exist here." : "")
                alert.addButton(withTitle: "Continue")
                alert.addButton(withTitle: "Replace")
                alert.addButton(withTitle: "Skip")
                alert.addButton(withTitle: "Keep Both")
                alert.addButton(withTitle: "Stop")
                alert.buttons[4].keyEquivalent = "\u{1b}"
                if remaining > 1 {
                    alert.showsSuppressionButton = true
                    alert.suppressionButton?.title = "Apply to All"
                }
                let response = alert.runModal()
                let all = alert.suppressionButton?.state == .on
                switch response {
                case .alertFirstButtonReturn: return ConflictAnswer(.merge, applyToAll: all)
                case .alertSecondButtonReturn: return ConflictAnswer(.replace, applyToAll: all)
                case .alertThirdButtonReturn: return ConflictAnswer(.skip, applyToAll: all)
                case NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertThirdButtonReturn.rawValue + 1):
                    return ConflictAnswer(.keepBoth, applyToAll: all)
                default: return .stop
                }
            }
            alert.messageText = "An item named “\(name)” already exists in this location. Do you want to replace it with the one you’re copying?"
            if remaining > 1 {
                alert.informativeText = "\(remaining) items have names that already exist here."
                alert.showsSuppressionButton = true
                alert.suppressionButton?.title = "Apply to All"
            }
            alert.addButton(withTitle: "Replace")
            alert.addButton(withTitle: "Skip")
            alert.addButton(withTitle: "Keep Both")
            alert.addButton(withTitle: "Stop")
            alert.buttons[3].keyEquivalent = "\u{1b}" // Esc stops
            let response = alert.runModal()
            let all = alert.suppressionButton?.state == .on
            switch response {
            case .alertFirstButtonReturn: return ConflictAnswer(.replace, applyToAll: all)
            case .alertSecondButtonReturn: return ConflictAnswer(.skip, applyToAll: all)
            case .alertThirdButtonReturn: return ConflictAnswer(.keepBoth, applyToAll: all)
            default: return .stop
            }
        }
    }
}
