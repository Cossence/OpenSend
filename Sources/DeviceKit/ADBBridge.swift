import Foundation

/// Optional faster copies from the phone over USB debugging (adb), for people
/// who've turned on Developer options. Only used for phone → Mac copies from
/// internal storage; anything else, or any adb problem, falls back to MTP.
///
/// adb isn't bundled: OpenSend uses the one from Android Studio or Homebrew.
public final class ADBBridge: @unchecked Sendable {
    public let executable: URL
    public let serial: String

    public init(executable: URL, serial: String) {
        self.executable = executable
        self.serial = serial
    }

    // MARK: Finding adb and the phone

    /// Where adb usually lives. OPENSEND_ADB overrides (used by tests).
    public static func candidatePaths(environment: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        var paths: [String] = []
        #if DEBUG
        if let custom = environment["OPENSEND_ADB"] { paths.append(custom) }
        #endif
        if let sdk = environment["ANDROID_HOME"] ?? environment["ANDROID_SDK_ROOT"] { paths.append(sdk + "/platform-tools/adb") }
        paths += [
            NSHomeDirectory() + "/Library/Android/sdk/platform-tools/adb",
            "/opt/homebrew/bin/adb",
            "/usr/local/bin/adb",
            "/opt/homebrew/Caskroom/android-platform-tools/latest/platform-tools/adb",
        ]
        return paths
    }

    public static func findExecutable(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        candidatePaths(environment: environment)
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    public enum DeviceState: String, Sendable, Equatable {
        case device, unauthorized, offline, other
    }

    /// Parses `adb devices -l`.
    public static func parseDevices(_ output: String) -> [(serial: String, state: DeviceState)] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 2, !line.hasPrefix("List of devices"), !line.hasPrefix("*") else { return nil }
            return (String(parts[0]), DeviceState(rawValue: String(parts[1])) ?? .other)
        }
    }

    public enum Status: Sendable, Equatable {
        case notInstalled
        /// USB debugging is off, or the phone isn't listed.
        case notConnected
        /// The phone is asking "Allow USB debugging?".
        case needsApproval
        case ready(serial: String)
    }

    /// Picks the phone matching the MTP serial number. With no serial to go
    /// by, a single real phone (not an emulator) is accepted.
    public static func match(_ devices: [(serial: String, state: DeviceState)], mtpSerial: String) -> Status {
        let phones = devices.filter { !$0.serial.hasPrefix("emulator-") }
        let candidates = mtpSerial.isEmpty ? phones : phones.filter { $0.serial.caseInsensitiveCompare(mtpSerial) == .orderedSame }
        let chosen = candidates.count == 1 ? candidates[0] : (mtpSerial.isEmpty ? nil : candidates.first)
        guard let chosen else { return .notConnected }
        switch chosen.state {
        case .device: return .ready(serial: chosen.serial)
        case .unauthorized: return .needsApproval
        default: return .notConnected
        }
    }

    /// Looks for adb and the phone. Starts adb's background server if it isn't running.
    public static func connect(mtpSerial: String, executable: URL? = findExecutable()) async -> (ADBBridge?, Status) {
        guard let executable else { return (nil, .notInstalled) }
        guard let output = try? await run(executable, ["devices", "-l"], timeout: 15) else { return (nil, .notConnected) }
        let status = match(parseDevices(output), mtpSerial: mtpSerial)
        if case .ready(let serial) = status { return (ADBBridge(executable: executable, serial: serial), status) }
        return (nil, status)
    }

    // MARK: Paths

    /// The phone's internal shared storage as adb sees it.
    public static let internalRoot = "/sdcard"

    /// An MTP path on internal storage, as an adb path ("/DCIM/a.jpg" → "/sdcard/DCIM/a.jpg").
    public static func adbPath(_ mtpPath: String) -> String {
        mtpPath == "/" ? internalRoot : internalRoot + (mtpPath.hasPrefix("/") ? mtpPath : "/" + mtpPath)
    }

    // MARK: Copying

    public struct File: Sendable {
        public var path: String
        public var size: Int64
        public var destination: URL
        public init(path: String, size: Int64, destination: URL) {
            self.path = path
            self.size = size
            self.destination = destination
        }
    }

    /// Copies files from internal storage, keeping dates (`pull -a`). Progress
    /// comes from watching the files grow. On Stop or failure, files that
    /// didn't arrive whole are removed; whole ones are kept.
    public func pull(_ files: [File], progress: @escaping @Sendable (TransferProgress) -> Void) async throws {
        let total = files.reduce(0) { $0 + $1.size }
        let started = Date()
        // adb pull puts files in one folder under their own names, so one call
        // per destination folder; a file getting a new name goes on its own.
        var batches: [[File]] = []
        for (_, group) in Dictionary(grouping: files, by: { $0.destination.deletingLastPathComponent().path }).sorted(by: { $0.key < $1.key }) {
            let renamed = group.filter { DevicePath.name(of: $0.path) != $0.destination.lastPathComponent }
            let kept = group.filter { DevicePath.name(of: $0.path) == $0.destination.lastPathComponent }
            if !kept.isEmpty { batches.append(kept) }
            batches += renamed.map { [$0] }
        }
        var finished: [File] = []
        for batch in batches {
            try Task.checkCancellation()
            let folder = batch[0].destination.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = batch.count == 1 ? batch[0].destination.path : folder.path
            let arguments = ["-s", serial, "pull", "-a"] + batch.map { Self.adbPath($0.path) } + [target]
            let done = finished
            let report: @Sendable () -> Void = {
                let current = batch + done
                let bytes = current.reduce(Int64(0)) { $0 + min(Self.size($1.destination) ?? 0, $1.size) }
                let whole = current.filter { Self.size($0.destination) == $0.size }.count
                let growing = batch.first { (Self.size($0.destination) ?? 0) < $0.size }
                let seconds = Date().timeIntervalSince(started)
                progress(TransferProgress(currentFileName: growing.map { DevicePath.name(of: $0.path) } ?? "",
                                          bytesDone: bytes, bytesTotal: total, filesDone: whole, filesTotal: files.count,
                                          speed: seconds > 0 ? Double(bytes) / seconds / 1_000_000 : 0))
            }
            do {
                try await runWatching(arguments, report: report)
            } catch {
                removeIncomplete(batch)
                throw error
            }
            finished += batch
        }
        let seconds = Date().timeIntervalSince(started)
        progress(TransferProgress(currentFileName: "", bytesDone: total, bytesTotal: total, filesDone: files.count,
                                  filesTotal: files.count, speed: seconds > 0 ? Double(total) / seconds / 1_000_000 : 0))
    }

    /// Runs adb, reporting progress 4 times a second. Stop ends it at once:
    /// adb, unlike MTP, can drop a file part-way safely.
    private func runWatching(_ arguments: [String], report: @escaping @Sendable () -> Void) async throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        let watcher = Task.detached {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                if !Task.isCancelled { report() }
            }
        }
        defer { watcher.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                process.terminationHandler = { _ in continuation.resume() }
                do { try process.run() } catch { continuation.resume(throwing: error) }
            }
        } onCancel: {
            process.interrupt()
        }
        if Task.isCancelled { throw CancellationError() }
        if process.terminationStatus != 0 {
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw DeviceError.other("Copying over USB debugging failed. " + message)
        }
    }

    private func removeIncomplete(_ group: [File]) {
        for file in group where Self.size(file.destination) != file.size {
            try? FileManager.default.removeItem(at: file.destination)
        }
    }

    static func size(_ url: URL) -> Int64? {
        // A URL remembers what it last read; this is used to watch files grow.
        var url = url
        url.removeAllCachedResourceValues()
        guard let v = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true else { return nil }
        return Int64(v.fileSize ?? 0)
    }

    // MARK: Running adb

    /// Runs adb and returns what it printed. Throws on failure or timeout.
    static func run(_ executable: URL, _ arguments: [String], timeout: TimeInterval) async throws -> String {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let out = Pipe()
        process.standardOutput = out
        process.standardError = Pipe()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            process.terminationHandler = { _ in continuation.resume() }
            do { try process.run() } catch { continuation.resume(throwing: error); return }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if process.isRunning { process.terminate() } }
        }
        let output = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard process.terminationStatus == 0 else { throw DeviceError.other("adb failed") }
        return output
    }
}
