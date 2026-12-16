import AppKit
import DeviceKit
import SwiftUI

/// Help ▸ Test Connection Speed: copies a few of the phone's photos to a
/// temporary folder (then deletes them) and shows how fast it went.
struct SpeedTestSheet: View {
    let model: BrowserModel
    @Environment(\.dismiss) private var dismiss
    @State private var result: SpeedTest.Result?
    @State private var error: String?
    @State private var progress: TransferProgress?
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Connection Speed", systemImage: "speedometer").font(.title3.bold())
            Text("Copies a few of the largest photos and videos to a temporary folder on your Mac, then deletes the copies. Nothing on the phone changes.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Group {
                if let result {
                    resultView(result)
                } else if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: progress?.fraction)
                        Text(progress.map { "Copying \($0.currentFileName)…" } ?? "Finding photos and videos to test with…")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 90, alignment: .topLeading)

            HStack {
                if let result {
                    Button(copied ? "Copied" : "Copy Report") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(result.report, forType: .string)
                        copied = true
                    }
                    .help("Copy the results as text, to share them or add your phone to the tested devices list")
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
        .task { await run() }
    }

    @ViewBuilder private func resultView(_ r: SpeedTest.Result) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(String(format: "%.1f", r.megabytesPerSecond)).font(.system(size: 34, weight: .semibold).monospacedDigit())
                Text("MB/s to your Mac").foregroundStyle(.secondary)
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                GridRow { Text("Copied").foregroundStyle(.secondary); Text("\(r.files) files, \(Formatting.size(r.bytes)) in \(String(format: "%.1f", r.copySeconds)) s") }
                GridRow { Text("Folder listing").foregroundStyle(.secondary); Text("\(r.listedItems) items in \(String(format: "%.2f", r.listingSeconds)) s") }
                if let link = r.link { GridRow { Text("USB link").foregroundStyle(.secondary); Text(link) } }
                GridRow { Text("Method").foregroundStyle(.secondary); Text(methodText) }
            }
            .font(.callout)
            if r.slowLink {
                Label("The phone is connected at USB 2.0 speed. A USB 3 cable (most USB-C to USB-C cables that came with a phone are USB 2) and a USB 3 port on the Mac can make copies several times faster, if the phone supports USB 3.",
                      systemImage: "cable.connector")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var methodText: String {
        switch model.fastCopyStatus {
        case .ready?: return "USB debugging (adb)"
        case .needsApproval?: return "MTP. Tap Allow on the phone’s “Allow USB debugging?” prompt to use adb."
        case .notConnected?: return "MTP. Turn on USB debugging in Developer options to use adb."
        default: return "MTP"
        }
    }

    private func run() async {
        guard let device = model.device, let storage = model.currentStorage ?? model.storages.first else {
            error = "Connect your phone first."
            return
        }
        do {
            result = try await SpeedTest.run(device: device, storage: storage.id) { p in
                Task { @MainActor in progress = p }
            }
        } catch is CancellationError {
        } catch let e as DeviceError {
            error = e.message
        } catch {
            self.error = error.localizedDescription
        }
    }
}
