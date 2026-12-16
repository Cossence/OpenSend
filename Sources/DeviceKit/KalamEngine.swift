import Foundation

/// Loads OpenMTP's Go engine (`kalam.dylib`) at runtime and calls it.
///
/// The engine's C interface takes JSON strings and reports results through
/// C callbacks of type `void (*)(char *json)`. It allows one call at a time,
/// so every call goes through one serial queue.
final class KalamEngine: @unchecked Sendable {
    static let shared = KalamEngine()

    private typealias Callback = @convention(c) (UnsafeMutablePointer<CChar>?) -> Void
    private typealias CallNoInput = @convention(c) (UnsafeRawPointer?) -> Void
    private typealias CallWithInput = @convention(c) (UnsafePointer<CChar>?, UnsafeRawPointer?) -> Void
    private typealias CallTransfer = @convention(c) (UnsafePointer<CChar>?, UnsafeRawPointer?, UnsafeRawPointer?, UnsafeRawPointer?) -> Void

    private let queue = DispatchQueue(label: "OpenSend.kalam", qos: .userInitiated)
    private var handle: UnsafeMutableRawPointer?
    private(set) var loadError: String?

    private init() {
        for url in Self.candidateURLs() where FileManager.default.fileExists(atPath: url.path) {
            if let h = dlopen(url.path, RTLD_NOW | RTLD_LOCAL) {
                handle = h
                return
            }
            loadError = String(cString: dlerror())
        }
        if loadError == nil {
            loadError = "kalam.dylib wasn't found. Build it with scripts/build-engine.sh."
        }
    }

    var isAvailable: Bool { handle != nil }

    private static func candidateURLs() -> [URL] {
        var urls: [URL] = []
        // A release build loads only the engine inside the app: never a library
        // named by the environment or found in the current folder.
        #if DEBUG
        if let custom = ProcessInfo.processInfo.environment["OPENSEND_KALAM_PATH"] {
            urls.append(URL(fileURLWithPath: custom))
        }
        #endif
        if let frameworks = Bundle.main.privateFrameworksURL {
            urls.append(frameworks.appendingPathComponent("kalam.dylib"))
        }
        if let resources = Bundle.main.resourceURL {
            urls.append(resources.appendingPathComponent("kalam.dylib"))
        }
        #if DEBUG
        // Running from `swift run` in the repository.
        urls.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Engine/build/kalam.dylib"))
        #endif
        return urls
    }

    private func symbol<T>(_ name: String, as type: T.Type) throws -> T {
        guard let handle else { throw DeviceError.engineUnavailable(loadError ?? "") }
        guard let sym = dlsym(handle, name) else {
            throw DeviceError.engineUnavailable("The engine has no function named \(name).")
        }
        return unsafeBitCast(sym, to: type)
    }

    // MARK: Callback plumbing
    //
    // C callbacks can't capture Swift context, so the active call's handlers
    // live in static storage. Only one engine call runs at a time.

    private static let lock = NSLock()
    nonisolated(unsafe) private static var onDone: ((String) -> Void)?
    nonisolated(unsafe) private static var onProgress: ((String) -> Void)?

    private static func take(_ ptr: UnsafeMutablePointer<CChar>?) -> String {
        guard let ptr else { return "{}" }
        let s = String(cString: ptr)
        free(ptr) // The engine allocates with C.CString and never frees.
        return s
    }

    private static let doneCallback: Callback = { ptr in
        let json = KalamEngine.take(ptr)
        lock.lock(); let handler = onDone; lock.unlock()
        handler?(json)
    }

    private static let progressCallback: Callback = { ptr in
        let json = KalamEngine.take(ptr)
        lock.lock(); let handler = onProgress; lock.unlock()
        handler?(json)
    }

    private static let ignoreCallback: Callback = { ptr in
        _ = KalamEngine.take(ptr)
    }

    private static func pointer(_ cb: Callback) -> UnsafeRawPointer {
        unsafeBitCast(cb, to: UnsafeRawPointer.self)
    }

    /// Runs one engine call on the serial queue and returns its decoded `data`.
    private func run(progress: ((String) -> Void)? = nil,
                     _ body: @escaping () throws -> Void) async throws -> Any? {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                let semaphore = DispatchSemaphore(value: 0)
                var result: String?
                Self.lock.lock()
                Self.onDone = { json in result = json; semaphore.signal() }
                Self.onProgress = progress
                Self.lock.unlock()
                do {
                    try body()
                } catch {
                    Self.lock.lock(); Self.onDone = nil; Self.onProgress = nil; Self.lock.unlock()
                    continuation.resume(throwing: error)
                    return
                }
                semaphore.wait()
                Self.lock.lock(); Self.onDone = nil; Self.onProgress = nil; Self.lock.unlock()
                #if DEBUG
                if ProcessInfo.processInfo.environment["OPENSEND_ENGINE_DEBUG"] == "1" {
                    FileHandle.standardError.write(Data("[kalam] \(String((result ?? "").prefix(600)))\n".utf8))
                }
                #endif
                do {
                    continuation.resume(returning: try Self.decode(result ?? "{}"))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    static func decode(_ json: String) throws -> Any? {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
            throw DeviceError.other("The engine sent a reply that couldn't be read.")
        }
        if let type = obj["errorType"] as? String, !type.isEmpty {
            throw mapError(type: type, message: obj["error"] as? String ?? "")
        }
        let data = obj["data"]
        return data is NSNull ? nil : data
    }

    static func mapError(type: String, message: String) -> DeviceError {
        switch type {
        case "ErrorMtpDetectFailed": return .noDevice
        case "ErrorDeviceLocked": return .deviceLocked
        case "ErrorAllowStorageAccess", "ErrorNoStorage": return .allowAccessNeeded
        case "ErrorMtpLockExists", "ErrorDeviceSetup": return .deviceBusy
        case "ErrorMultipleDevice": return .multipleDevices
        case "ErrorDeviceChanged": return .disconnected
        case "ErrorStorageFull": return .storageFull
        case "ErrorFileNotFound", "ErrorInvalidPath": return .notFound
        case "ErrorFilePermission": return .permissionDenied
        case _ where message == "ErrorMoveUnsupported":
            return .other("This phone can’t move files between folders directly. Copy them to the new folder, then delete the originals.")
        default: return .other(message.isEmpty ? type : message)
        }
    }

    private static func json(_ value: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: value)) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Calls

    func call(_ name: String) async throws -> Any? {
        let fn = try symbol(name, as: CallNoInput.self)
        return try await run { fn(Self.pointer(Self.doneCallback)) }
    }

    func call(_ name: String, input: [String: Any]) async throws -> Any? {
        let fn = try symbol(name, as: CallWithInput.self)
        let payload = Self.json(input)
        return try await run {
            payload.withCString { fn($0, Self.pointer(Self.doneCallback)) }
        }
    }

    /// Runs a copy. Cancelling the task asks the engine to stop after the file
    /// in flight (MTP can't abandon one part-way), then throws CancellationError.
    func transfer(_ name: String, input: [String: Any], progress: @escaping (String) -> Void) async throws {
        let fn = try symbol(name, as: CallTransfer.self)
        let payload = Self.json(input)
        let cancel = try? symbol("CancelTransfer", as: (@convention(c) () -> Void).self)
        do {
            _ = try await withTaskCancellationHandler {
                try await run(progress: progress) {
                    payload.withCString {
                        fn($0, Self.pointer(Self.ignoreCallback), Self.pointer(Self.progressCallback), Self.pointer(Self.doneCallback))
                    }
                }
            } onCancel: {
                cancel?()
            }
        } catch DeviceError.other(let message) where message == "ErrorCancelled" {
            throw CancellationError()
        }
        // A cancel that arrived after the last file: the copy is complete, keep it.
    }
}
