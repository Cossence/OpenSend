import DeviceKit
import SwiftUI
import UserNotifications

/// Opens a Privacy & Security pane in System Settings.
enum PrivacySettings {
    enum Pane: String {
        case filesAndFolders = "Privacy_FilesAndFolders"
        case fullDiskAccess = "Privacy_AllFiles"
        case notifications = "Notifications"
    }

    static func open(_ pane: Pane) {
        let url = pane == .notifications
            ? URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!
            : URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane.rawValue)")!
        NSWorkspace.shared.open(url)
    }
}

/// Settings ▸ Permissions: what OpenSend uses, why, and what's allowed now.
/// macOS keeps the actual permissions and remembers each answer; this page
/// shows them and lets you ask once, up front, or change them later.
struct PermissionsView: View {
    @State private var statuses: [MacFolderAccess.Folder: MacFolderAccess.Status] = [:]
    @State private var fullDisk = MacFolderAccess.hasFullDiskAccess
    @State private var notifications: UNAuthorizationStatus = .notDetermined

    var body: some View {
        Form {
            Section {
                ForEach(MacFolderAccess.Folder.allCases, id: \.self) { folder in
                    LabeledContent {
                        HStack {
                            badge(statuses[folder] ?? .notAskedYet)
                            switch statuses[folder] ?? .notAskedYet {
                            case .notAskedYet:
                                Button("Ask Now") { ask(folder) }
                            case .allowed, .notAllowed:
                                Button("Change…") { PrivacySettings.open(.filesAndFolders) }
                            }
                        }
                    } label: {
                        Text(folder.rawValue)
                        Text("To show it in the Mac pane and copy to and from it.")
                    }
                }
                if statuses.values.contains(.notAskedYet) {
                    Button("Ask for All Now") { MacFolderAccess.Folder.allCases.forEach(ask) }
                }
            } header: {
                Text("Mac folders")
            } footer: {
                Text("macOS asks once for each of these, the first time you open it in OpenSend, and remembers your answer. Other folders don’t need permission.")
            }

            Section("Optional") {
                LabeledContent {
                    HStack {
                        badge(fullDisk ? .allowed : .notAskedYet, off: "Off")
                        Button("Change…") { PrivacySettings.open(.fullDiskAccess) }
                    }
                } label: {
                    Text("Full Disk Access")
                    Text("Lets OpenSend open every folder without asking. Not needed for normal use.")
                }
                LabeledContent {
                    HStack {
                        badge(notifications == .authorized || notifications == .provisional ? .allowed
                              : notifications == .denied ? .notAllowed : .notAskedYet)
                        Button("Change…") { PrivacySettings.open(.notifications) }
                    }
                } label: {
                    Text("Notifications")
                    Text("Tells you when a long copy finishes while OpenSend is in the background.")
                }
            }

            Section {
                LabeledContent("USB access to your phone") {
                    Text("No permission needed").foregroundStyle(.secondary)
                }
            } footer: {
                Text("On the phone itself, allow “File transfer” when it asks after you plug it in.")
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func refresh() {
        for folder in MacFolderAccess.Folder.allCases { statuses[folder] = MacFolderAccess.status(folder) }
        fullDisk = MacFolderAccess.hasFullDiskAccess
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let status = settings.authorizationStatus
            Task { @MainActor in notifications = status }
        }
    }

    /// Opening the folder makes macOS ask (once); the answer is then recorded.
    private func ask(_ folder: MacFolderAccess.Folder) {
        do {
            _ = try FileManager.default.contentsOfDirectory(atPath: folder.url.path)
            MacFolderAccess.record(folder.url, error: nil)
        } catch {
            MacFolderAccess.record(folder.url, error: error)
        }
        refresh()
    }

    private func badge(_ status: MacFolderAccess.Status, off: String = "Not asked yet") -> some View {
        let (text, color): (String, Color) = switch status {
        case .allowed: ("Allowed", .green)
        case .notAllowed: ("Not allowed", .red)
        case .notAskedYet: (off, .secondary)
        }
        return Label(text, systemImage: "circle.fill")
            .labelStyle(.titleAndIcon)
            .font(.callout)
            .foregroundStyle(color)
            .symbolRenderingMode(.monochrome)
            .imageScale(.small)
    }
}
