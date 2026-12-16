import AppKit
import DeviceKit
import SwiftUI

/// "Back Up Photos & Videos": works out what's new, then copies it in the copies list.
@MainActor
@Observable
final class BackupModel {
    enum Phase {
        case checking
        case ready(PhotoBackup.Plan)
        case failed(String)
    }

    var phase: Phase = .checking
    var destination: URL {
        didSet { UserDefaults.standard.set(destination.path, forKey: Self.key(for: browser)) }
    }
    private unowned let browser: BrowserModel
    private var task: Task<Void, Never>?

    init(browser: BrowserModel) {
        self.browser = browser
        if let saved = UserDefaults.standard.string(forKey: Self.key(for: browser)) {
            destination = URL(fileURLWithPath: saved, isDirectory: true)
        } else {
            let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
            destination = pictures.appendingPathComponent("\(browser.deviceName) Backup", isDirectory: true)
        }
    }

    /// One backup folder per phone.
    private static func key(for browser: BrowserModel) -> String {
        "backupFolder-" + (browser.device?.info.serialNumber.nilIfEmpty ?? browser.deviceName)
    }

    /// Phone folders plus every memory card, labelled by its name.
    var sources: [PhotoBackup.Source] {
        browser.storages.flatMap { storage in
            PhotoBackup.defaultFolders.map {
                PhotoBackup.Source(storageID: storage.id, path: $0, label: storage.isRemovable ? storage.name : "")
            }
        }
    }

    func check() {
        task?.cancel()
        guard let device = browser.device else { phase = .failed("Connect your phone first."); return }
        phase = .checking
        let sources = sources, destination = destination
        task = Task {
            do {
                let plan = try await PhotoBackup.plan(sources: sources, device: device, destination: destination)
                guard !Task.isCancelled else { return }
                phase = .ready(plan)
            } catch is CancellationError {
            } catch {
                phase = .failed((error as? DeviceError)?.message ?? error.localizedDescription)
            }
        }
    }

    func cancel() { task?.cancel() }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Choose where to keep the backup of your phone’s photos and videos."
        panel.directoryURL = destination.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        destination = url
        check()
    }

    var freeSpace: Int64? { PhotoBackup.freeSpace(at: destination) }

    func start(_ plan: PhotoBackup.Plan) {
        guard let device = browser.device else { return }
        try? FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        browser.transfers.backup(plan, from: device, to: destination, sources: sources)
    }
}

struct BackupSheet: View {
    @State var backup: BackupModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "photo.stack")
                    .font(.system(size: 34))
                    .foregroundStyle(.tint)
                    .frame(width: 44)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Back Up Photos & Videos").font(.title3.bold())
                    Text("Copies the photos and videos in DCIM, Pictures and Movies to your Mac. Only new ones are copied, with their original folders and dates. If a backup stops, run it again to carry on where it left off.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            GroupBox {
                HStack {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: FileManager.default.fileExists(atPath: backup.destination.path)
                        ? backup.destination.path : backup.destination.deletingLastPathComponent().path))
                        .resizable().frame(width: 20, height: 20)
                    Text(backup.destination.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .lineLimit(1).truncationMode(.middle)
                        .help(backup.destination.path)
                    Spacer()
                    Button("Change…") { backup.chooseFolder() }
                }
                .padding(4)
            } label: {
                Text("Back up to")
            }

            status
                .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)

            HStack {
                if case .ready = backup.phase, FileManager.default.fileExists(atPath: backup.destination.path) {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([backup.destination]) }
                }
                Spacer()
                Button("Cancel") { backup.cancel(); dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(startTitle) {
                    if case .ready(let plan) = backup.phase { backup.start(plan) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canStart)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear { backup.check() }
    }

    @ViewBuilder private var status: some View {
        switch backup.phase {
        case .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Checking what’s new on your phone…").foregroundStyle(.secondary)
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        case .ready(let plan) where plan.isUpToDate:
            VStack(alignment: .leading, spacing: 4) {
                Label("Everything is backed up", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green).font(.headline)
                Text("\(plan.alreadyBackedUp.formatted()) photos and videos · \(Formatting.size(plan.bytesAlreadyBackedUp))")
                    .foregroundStyle(.secondary)
            }
        case .ready(let plan):
            VStack(alignment: .leading, spacing: 4) {
                Text("\(plan.toCopy.count.formatted()) new · \(Formatting.size(plan.bytesToCopy))")
                    .font(.headline)
                if plan.alreadyBackedUp > 0 {
                    Text("\(plan.alreadyBackedUp.formatted()) already backed up, skipped")
                        .foregroundStyle(.secondary)
                }
                if plan.replacing > 0 {
                    Text("\(plan.replacing) cut short or changed since the last backup, copied again")
                        .foregroundStyle(.secondary)
                }
                if let free = backup.freeSpace, plan.bytesToCopy > free {
                    Label("Not enough space on your Mac: \(Formatting.size(free)) available.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    private var canStart: Bool {
        guard case .ready(let plan) = backup.phase, !plan.isUpToDate else { return false }
        if let free = backup.freeSpace, plan.bytesToCopy > free { return false }
        return true
    }

    private var startTitle: String {
        if case .ready(let plan) = backup.phase, plan.isUpToDate { return "Back Up" }
        return "Back Up"
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
