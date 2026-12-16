import AppKit
import DeviceKit
import SwiftUI
import TipKit

@main
struct OpenSendApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate

    init() { FeatureTips.configure() }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .windowToolbarStyle(.unified)
        .commands { BrowserCommands() }

        Settings {
            SettingsView()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        LocalCache.trimSoon()
        // When started from `swift run`, become a normal app with a Dock icon and menu bar.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        Updater.shared.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// Finder's menus and shortcuts, for the window in front.
struct BrowserCommands: Commands {
    @FocusedValue(\.browser) private var model

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { Updater.shared.checkNow() }
        }

        CommandGroup(after: .newItem) {
            Button("New Folder") { model?.newFolderInActivePane() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(!connected)
            Divider()
            Button("Open") { model?.openActiveSelection() }
                .keyboardShortcut(.downArrow, modifiers: .command)
                .disabled(!hasSelection)
            Button("Copy to Downloads") { model?.copySelectionToDownloads() }
                .keyboardShortcut("d", modifiers: [.command, .option])
                .disabled(!hasSelection)
            Button("Copy to…") { model?.chooseFolderAndCopySelection() }
                .disabled(!hasSelection)
            Button("Copy from Mac…") { model?.chooseFilesToUpload() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(!connected)
            Button("Move to Folder on Phone…") { model?.chooseFolderAndMoveSelection() }
                .disabled(!hasSelection)
            Button("Add to Sidebar") { model?.addSelectionToSidebar() }
                .keyboardShortcut("t", modifiers: [.command, .control])
                .disabled(model?.selectedItems.contains(where: \.isFolder) != true)
            Button("Back Up Photos & Videos…") { model?.showingBackup = true }
                .keyboardShortcut("b", modifiers: [.command, .shift])
                .disabled(!connected)
            Divider()
            Button("Get Info") { model?.showPreviewPane = true }
                .keyboardShortcut("i")
                .disabled(!hasSelection)
            Button("Rename") { model?.renameActiveSelection() }
                .disabled(!hasSelection)
            Button("Quick Look") { model?.quickLookActive() }
                .keyboardShortcut("y")
                .disabled(!hasSelection)
            Divider()
            Button("Duplicate") { model?.duplicateActiveSelection() }
                .keyboardShortcut("d")
                .disabled(model?.macPaneActive != true || !hasSelection)
            Button("Show in Finder") { model?.showActiveSelectionInFinder() }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(model?.macPaneActive != true || !hasSelection)
            Button(model?.macPaneActive == true ? "Move to Trash" : "Delete…") { model?.deleteActiveSelection() }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(!hasSelection)
            Divider()
            Button("Eject") { model?.eject() }
                .keyboardShortcut("e")
                .disabled(!connected)
        }

        // Finder's Copy / Paste / Move Item Here. In a text field (renaming,
        // search) they act on the text as usual.
        CommandGroup(replacing: .pasteboard) {
            Button("Cut") { Self.sendToText(#selector(NSText.cut(_:))) }
                .keyboardShortcut("x")
            Button("Copy") {
                if Self.editingText { Self.sendToText(#selector(NSText.copy(_:))) } else { model?.copyToClipboard() }
            }
            .keyboardShortcut("c")
            Button("Paste") {
                if Self.editingText { Self.sendToText(#selector(NSText.paste(_:))) } else { model?.pasteFromClipboard(move: false) }
            }
            .keyboardShortcut("v")
            Button("Move Item Here") { model?.pasteFromClipboard(move: true) }
                .keyboardShortcut("v", modifiers: [.command, .option])
                .disabled(!connected)
            Button("Select All") {
                if Self.editingText { Self.sendToText(#selector(NSText.selectAll(_:))) } else { model?.selectAllItems() }
            }
            .keyboardShortcut("a")
        }

        CommandGroup(after: .toolbar) {
            Picker("View", selection: Binding(get: { model?.viewMode ?? .icons }, set: { model?.viewMode = $0 })) {
                Text("as Icons").keyboardShortcut("1").tag(ViewMode.icons)
                Text("as List").keyboardShortcut("2").tag(ViewMode.list)
                Text("as Columns").keyboardShortcut("3").tag(ViewMode.columns)
            }
            .pickerStyle(.inline)
            .disabled(!connected)
            Divider()
            Button(model?.showPathBar == true ? "Hide Path Bar" : "Show Path Bar") { model?.showPathBar.toggle() }
                .keyboardShortcut("p", modifiers: [.command, .option])
            Button(model?.showStatusBar == true ? "Hide Status Bar" : "Show Status Bar") { model?.showStatusBar.toggle() }
                .keyboardShortcut("/")
            Button(model?.showPreviewPane == true ? "Hide Preview" : "Show Preview") { model?.showPreviewPane.toggle() }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            Button(model?.showMacPane == true ? "Hide Mac Folder" : "Show Mac Folder Side by Side") { model?.showMacPane.toggle() }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(!connected)
            Divider()
            Button(model?.showHiddenFiles == true ? "Hide Hidden Files" : "Show Hidden Files") { model?.showHiddenFiles.toggle() }
                .keyboardShortcut(".", modifiers: [.command, .shift])
            Button("Reload") { Task { await model?.reload() } }
                .keyboardShortcut("r")
                .disabled(!connected)
        }

        CommandGroup(after: .help) {
            Button("Show Tips Again") { FeatureTips.showAgain() }
            Button("Test Connection Speed…") { model?.showingSpeedTest = true }
                .disabled(!connected)
        }

        CommandMenu("Go") {
            Button("Back") { model?.goBack() }
                .keyboardShortcut("[")
                .disabled(model?.canGoBack != true)
            Button("Forward") { model?.goForward() }
                .keyboardShortcut("]")
                .disabled(model?.canGoForward != true)
            Button("Enclosing Folder") { model?.goUp() }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(model?.canGoUp != true)
            Divider()
            ForEach(model?.storages ?? []) { storage in
                Button(storage.name) { model?.open(storage: storage) }
            }
            Button("Storage") { model?.showingStorage = true }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(!connected)
            #if DEBUG
            Divider()
            Button("Demo Phone") { model?.openDemoPhone() }
            #endif
        }
    }

    private var connected: Bool { model?.state == .connected }

    /// A text field (rename, search) is being edited.
    @MainActor static var editingText: Bool { NSApp.keyWindow?.firstResponder is NSText }
    @MainActor static func sendToText(_ action: Selector) { NSApp.sendAction(action, to: nil, from: nil) }
    private var hasSelection: Bool { model?.hasActiveSelection ?? false }
}

struct SettingsView: View {
    @AppStorage("showHiddenFiles") private var showHiddenFiles = false
    @AppStorage(FastCopies.key) private var fasterCopies = false
    @AppStorage(ConnectSound.key) private var connectSound = true
    @AppStorage(DropChoice.key) private var dropChoice = DropChoice.ask.rawValue
    @State private var cacheSize: Int64 = 0
    private let adbFound = ADBBridge.findExecutable() != nil

    var body: some View {
        TabView {
            general.tabItem { Label("General", systemImage: "gearshape") }
            PermissionsView().tabItem { Label("Permissions", systemImage: "hand.raised") }
        }
        .frame(width: 480, height: 460)
    }

    private var general: some View {
        Form {
            Toggle("Show hidden files", isOn: $showHiddenFiles)
            Toggle("Play a sound when a phone connects", isOn: $connectSound)
            Picker(selection: $dropChoice) {
                ForEach(DropChoice.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
            } label: {
                Text("Dragging between phone and Mac")
                Text("Copy keeps the originals. Move removes them once each item has arrived complete.")
            }
            Toggle(isOn: $fasterCopies) {
                Text("Faster copies over USB debugging")
                Text(adbFound
                     ? "Copies from the phone use adb when USB debugging is on in the phone’s Developer options, and MTP otherwise. Memory cards always use MTP."
                     : "Needs adb, from Android Studio or “brew install android-platform-tools”. When USB debugging is on in the phone’s Developer options, copies from the phone use it.")
            }
            .disabled(!adbFound && !fasterCopies)
            if let updater = Updater.shared.updater {
                Toggle(isOn: Binding(get: { updater.automaticallyChecksForUpdates },
                                     set: { updater.automaticallyChecksForUpdates = $0
                                            updater.automaticallyDownloadsUpdates = $0 })) {
                    Text("Update automatically")
                    Text("Checks GitHub for new versions, downloads them and asks you to restart.")
                }
            }
            LabeledContent("Phone engine") {
                Text(KalamDevice.isEngineAvailable ? "Installed" : "Not installed")
                    .foregroundStyle(.secondary)
            }
            LabeledContent {
                Button("Empty Cache") {
                    try? FileManager.default.removeItem(at: LocalCache.root)
                    cacheSize = 0
                }
            } label: {
                Text("Preview cache")
                Text("\(Formatting.size(cacheSize)) of \(Formatting.size(LocalCache.limit)) used. Copies made for Quick Look, opening and thumbnails, on this Mac only. The oldest are removed automatically.")
            }
            .task { cacheSize = await Task.detached { LocalCache.size() }.value }
            Text("Inspired by OpenMTP by Ganesh Rathinavel. Phone support uses OpenMTP’s MTP engine (MIT licence).")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}
