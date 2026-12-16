import AppKit
import DeviceKit
import SwiftUI
import TipKit

struct ContentView: View {
    @State private var model = BrowserModel()
    @AppStorage(FastCopies.key) private var fasterCopies = false
    private var tips: TipsState { TipsState.shared }
    private var sideBySideTip: SideBySideTip { SideBySideTip(generation: tips.generation) }
    private var storageTip: StorageTip { StorageTip(generation: tips.generation) }
    private var copiesTip: CopiesTip { CopiesTip(generation: tips.generation) }
    private var backupTip: BackupTip { BackupTip(generation: tips.generation) }
    private var slowCableTip: SlowCableTip { SlowCableTip(generation: tips.generation) }
    private var fasterCopiesTip: FasterCopiesTip { FasterCopiesTip(generation: tips.generation) }
    @State private var bannerName: String?
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        NavigationSplitView {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 160, ideal: 200, max: 300)
        } detail: {
            // The toolbar, search and inspector belong to the detail column.
            // Attached to the split view instead, macOS 26 gives the trailing
            // items to the (hidden) inspector and hides them behind ».
            detail
                .animation(.smooth(duration: 0.4), value: model.state == .connected)
                .overlay(alignment: .bottomTrailing) {
                    CopiesCornerBadge(center: model.transfers)
                        .padding(.trailing, 14)
                        .padding(.bottom, 58)
                        .animation(.smooth(duration: 0.3), value: model.transfers.activeJobs.isEmpty)
                }
                .overlay(alignment: .top) {
                    if let bannerName {
                        ConnectedBanner(name: bannerName).padding(.top, 14)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                            .allowsHitTesting(false)
                    }
                }
                .navigationTitle(model.state == .connected ? model.title : "OpenSend")
                .toolbar(id: "browser") { toolbar }
                .searchable(text: $model.searchText, placement: .toolbar, prompt: model.searchScope == .phone ? "Search \(model.deviceName)" : "Search")
                .searchScopes($model.searchScope) {
                    Text("This Folder").tag(SearchScope.folder)
                    Text(model.deviceName).tag(SearchScope.phone)
                }
                .onChange(of: model.searchText) { _, _ in model.searchChanged() }
                .onChange(of: model.searchScope) { _, _ in model.searchChanged() }
                .overlay {
                    if model.isSearchingPhone, model.isIndexing {
                        VStack(spacing: 8) {
                            ProgressView()
                            Text("Searching all of \(model.deviceName)…").font(.headline)
                            Text("The first search reads every file name on the phone, which can take up to a minute. Later searches are instant.")
                                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                        .padding(24)
                        .frame(maxWidth: 360)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    } else if model.isSearchingPhone, model.phoneResults.isEmpty {
                        ContentUnavailableView.search(text: model.searchText)
                    }
                }
                .inspector(isPresented: $model.showPreviewPane) {
                    Group {
                        if let item = model.selectedItems.first, model.selection.count == 1 {
                            FilePreview(model: model, item: item)
                        } else {
                            Text(model.selection.isEmpty ? "No Selection" : "\(model.selection.count) items")
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .inspectorColumnWidth(min: 220, ideal: 260, max: 360)
                }
        }
        .background(WindowKeys(model: model))
        .focusedSceneValue(\.browser, model)
        .alert(item: $model.alert) { info in
            Alert(title: Text(info.title), message: Text(info.message))
        }
        .sheet(isPresented: $model.showingBackup) { BackupSheet(backup: BackupModel(browser: model)) }
        .sheet(isPresented: $model.showingSpeedTest) { SpeedTestSheet(model: model) }
        .sheet(isPresented: Binding(get: { !model.resumeOffer.isEmpty }, set: { if !$0 { model.resumeOffer = [] } })) {
            ResumeSheet(model: model)
        }
        .sheet(isPresented: Binding(get: { model.moveCandidates != nil }, set: { if !$0 { model.moveCandidates = nil } })) {
            if let items = model.moveCandidates { MoveToFolderSheet(model: model, items: items) }
        }
        .onChange(of: model.selection) { _, _ in model.quickLook.selectionChanged() }
        .onAppear { model.start(); LaunchSplash.show() }
        .onChange(of: fasterCopies) { _, _ in Task { await model.setUpFastCopies() } }
        .onChange(of: model.state == .connected, initial: true) { _, connected in
            FeatureTips.connected = connected
            guard connected else { return }
            FeatureTips.slowCable = PhoneDiagnosis.connectedPhone()?.isSlowLink ?? false
            ConnectSound.play()
            withAnimation(.spring(response: 0.45, dampingFraction: 0.8)) { bannerName = model.deviceName }
            Task {
                try? await Task.sleep(for: .seconds(2.2))
                withAnimation(.easeOut(duration: 0.35)) { bannerName = nil }
            }
        }
        .onChange(of: model.location?.path) { _, path in
            if let path, ["/DCIM", "/Pictures"].contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
                FeatureTips.openedPhotos = true
            }
        }
        .onChange(of: model.showingBackup) { _, on in if on { backupTip.invalidate(reason: .actionPerformed); FeatureTips.step = max(FeatureTips.step, 3) } }
        .tipViewStyle(MacTipStyle())
        .frame(minWidth: 760, minHeight: 480)
    }

    @ViewBuilder private var detail: some View {
        switch model.state {
        case .connected:
            connectedContent
                .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.97)).combined(with: .offset(y: 8)),
                                        removal: .opacity))
        case .searching:
            ProgressView("Looking for a phone…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
        default:
            notConnected
        }
    }

    /// Connect screens (waiting, problems): the same views, faded in and out.
    private var notConnected: some View { connectedContent.transition(.opacity) }

    @ViewBuilder private var connectedContent: some View {
        switch model.state {
        case .connected:
            if model.showingStorage {
                StoragePage(model: model.storageModel)
            } else if model.showMacPane {
                HSplitView {
                    VStack(spacing: 0) {
                        PhonePaneHeader(model: model)
                        Divider()
                        phoneBrowser
                    }
                    .frame(minWidth: 320)
                    .simultaneousGesture(TapGesture().onEnded { model.activePane = .phone })
                    MacPaneView(model: model, pane: model.macPane).frame(minWidth: 280)
                        .simultaneousGesture(TapGesture().onEnded { model.activePane = .mac })
                        .onChange(of: model.macPane.selection) { _, new in if !new.isEmpty { model.activePane = .mac } }
                }
            } else {
                phoneBrowser
            }
        case .searching:
            ProgressView("Looking for a phone…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .waiting(let problem):
            ConnectView(model: model, problem: problem)
        }
    }

    private var phoneBrowser: some View {
            VStack(spacing: 0) {
                Group {
                    switch model.viewMode {
                    case .icons: IconBrowserView(model: model)
                    case .list: ListBrowserView(model: model)
                    case .columns: ColumnBrowserView(model: model)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .dropDestination(for: URL.self) { urls, _ in
                    model.dropOnPhone(urls)
                    return true
                }
                TipView(slowCableTip, arrowEdge: nil) { _ in
                    slowCableTip.invalidate(reason: .actionPerformed)
                    model.showingSpeedTest = true
                }
                .padding(8)
                TipView(fasterCopiesTip, arrowEdge: nil) { _ in
                    fasterCopiesTip.invalidate(reason: .actionPerformed)
                    openSettings()
                }
                .padding(8)
                if model.showPathBar || model.showStatusBar {
                    Divider()
                }
                if model.showPathBar { PathBar(model: model) }
                if model.showPathBar && model.showStatusBar { Divider() }
                if model.showStatusBar { StatusBar(model: model) }
            }
    }

    // A customizable toolbar, like Finder's: right-click it for "Icon and Text"
    // to show a label under every button, or to add and remove buttons.
    @ToolbarContentBuilder private var toolbar: some CustomizableToolbarContent {
        ToolbarItem(id: "navigation", placement: .navigation) {
            ControlGroup {
                Button { model.goBack() } label: { Label("Back", systemImage: "chevron.left") }
                    .disabled(!model.canGoBack)
                    .help("See folders you viewed previously")
                Button { model.goForward() } label: { Label("Forward", systemImage: "chevron.right") }
                    .disabled(!model.canGoForward)
                    .help("See folders you viewed previously")
            } label: {
                Label("Back/Forward", systemImage: "chevron.left")
            }
            .controlGroupStyle(.navigation)
        }
        .customizationBehavior(.disabled)
        ToolbarItem(id: "view", placement: .primaryAction) {
            Picker(selection: $model.viewMode) {
                ForEach(ViewMode.allCases) { mode in
                    Label(mode.title, systemImage: mode.symbol).tag(mode)
                }
            } label: {
                Label("View", systemImage: "square.grid.2x2")
            }
            .pickerStyle(.segmented)
            .labelStyle(.iconOnly)
            .help("Change the item view")
            .disabled(model.state != .connected || (model.showingStorage && model.storageModel.openSection == nil))
            // In side-by-side view each pane has its own switcher in its header.
            .opacity(model.showMacPane ? 0 : 1)
            .frame(width: model.showMacPane ? 0 : nil)
            .allowsHitTesting(!model.showMacPane)
            .accessibilityHidden(model.showMacPane)
        }
        ToolbarItem(id: "action", placement: .primaryAction) {
            Menu {
                ItemContextMenu(model: model, ids: model.selection)
            } label: {
                Label("Action", systemImage: "ellipsis.circle")
            }
            .help("Perform tasks with the selected items")
            .disabled(model.state != .connected)
        }
        ToolbarItem(id: "sideBySide", placement: .primaryAction) {
            Toggle(isOn: $model.showMacPane) {
                Label("Side by Side", systemImage: "rectangle.split.2x1")
            }
            .help("Show a Mac folder side by side for drag and drop (⇧⌘M)")
            .disabled(model.state != .connected)
            .popoverTip(sideBySideTip, arrowEdge: .top, action: TipButton.handle(sideBySideTip, next: 1))
            .task(id: tips.generation) { await FeatureTips.follow(sideBySideTip, index: 0) }
            .onChange(of: model.showMacPane) { _, on in if on { sideBySideTip.invalidate(reason: .actionPerformed); FeatureTips.step = max(FeatureTips.step, 1) } }
        }
        ToolbarItem(id: "storage", placement: .primaryAction) {
            Toggle(isOn: Binding(get: { model.showingStorage }, set: { on in
                if on { storageTip.invalidate(reason: .actionPerformed); FeatureTips.step = max(FeatureTips.step, 2) }
                model.showingStorage = on
            })) {
                Label("Storage", systemImage: "chart.pie")
            }
            .help("Analyse and clean up the phone’s storage (⌥⌘S)")
            .disabled(model.state != .connected)
            .popoverTip(storageTip, arrowEdge: .top, action: TipButton.handle(storageTip, next: 2))
            .task(id: tips.generation) { await FeatureTips.follow(storageTip, index: 1) }
        }
        ToolbarItem(id: "backup", placement: .primaryAction) {
            Button { model.showingBackup = true } label: {
                Label("Back Up", systemImage: "photo.badge.arrow.down")
            }
            .help("Back up new photos and videos to your Mac (⇧⌘B)")
            .disabled(model.state != .connected)
            .task(id: tips.generation) { await FeatureTips.follow(backupTip, index: 2) }
            .popoverTip(backupTip, arrowEdge: .top) { action in
                backupTip.invalidate(reason: .actionPerformed)
                FeatureTips.step = max(FeatureTips.step, 3)
                if action.id == "backup" { model.showingBackup = true }
            }
        }
        ToolbarItem(id: "copies", placement: .primaryAction) {
            TransfersButton(center: model.transfers) {
                copiesTip.invalidate(reason: .actionPerformed)
                FeatureTips.step = max(FeatureTips.step, 4)
            }
                .popoverTip(copiesTip, arrowEdge: .top, action: TipButton.handle(copiesTip, next: 4))
                .task(id: tips.generation) { await FeatureTips.follow(copiesTip, index: 3) }
        }
    }

}

/// Finder-style sidebar: the phone's storages, and Mac folders you can drop files on.
enum SidebarItem: Hashable {
    case storage(UInt32)
    case storageAnalysis
}

struct SidebarView: View {
    let model: BrowserModel

    private static let macPlaces: [(String, String, FileManager.SearchPathDirectory)] = [
        ("Desktop", "menubar.dock.rectangle", .desktopDirectory),
        ("Documents", "doc", .documentDirectory),
        ("Downloads", "arrow.down.circle", .downloadsDirectory),
        ("Pictures", "photo", .picturesDirectory),
        ("Movies", "film", .moviesDirectory),
    ]

    var body: some View {
        List(selection: Binding<SidebarItem?>(
            get: { model.showingStorage ? .storageAnalysis : model.location.map { .storage($0.storage) } },
            set: { item in
                switch item {
                case .storageAnalysis:
                    model.showingStorage = true
                case .storage(let id):
                    if let storage = model.storages.first(where: { $0.id == id }) { model.open(storage: storage) }
                case nil:
                    break
                }
            }
        )) {
            if model.state == .connected {
                Section {
                    ForEach(model.storages) { storage in
                        Label(storage.name, systemImage: storage.isRemovable ? "sdcard" : "internaldrive")
                            .tag(SidebarItem.storage(storage.id))
                            .help("\(Formatting.size(storage.freeSpace)) available of \(Formatting.size(storage.capacity))")
                            .dropDestination(for: URL.self) { urls, _ in
                                model.open(storage: storage)
                                model.dropOnPhone(urls, into: "/")
                                return true
                            }
                    }
                    Label("Storage", systemImage: "chart.pie")
                        .tag(SidebarItem.storageAnalysis)
                        .help("See what’s using space on \(model.deviceName) and clean up")
                    Label("Back Up Photos", systemImage: "photo.badge.arrow.down")
                        .selectionDisabled()
                        .contentShape(Rectangle())
                        .onTapGesture { model.showingBackup = true }
                        .help("Copy new photos and videos from \(model.deviceName) to your Mac")
                } header: {
                    HStack {
                        Text(model.deviceName)
                        Spacer()
                        Button { model.eject() } label: { Image(systemName: "eject.fill") }
                            .buttonStyle(.plain)
                            .help("Eject “\(model.deviceName)”")
                            .accessibilityLabel("Eject \(model.deviceName)")
                    }
                }
            }
            if model.state == .connected, !model.favourites.items.isEmpty {
                Section("Favourites") {
                    ForEach(model.favourites.items, id: \.self) { fav in
                        Label(fav.name, systemImage: "folder")
                            .selectionDisabled()
                            .contentShape(Rectangle())
                            .onTapGesture { model.open(fav) }
                            .help(fav.path)
                            .contextMenu {
                                Button("Remove from Sidebar") {
                                    model.favourites.remove(fav.storageID, fav.path)
                                    model.saveFavourites()
                                }
                            }
                            .dropDestination(for: URL.self) { urls, _ in
                                model.dropOnPhone(urls, into: fav.path)
                                return true
                            }
                    }
                    .onMove { from, to in
                        model.favourites.move(from: from, to: to)
                        model.saveFavourites()
                    }
                }
            }
            Section("On This Mac") {
                ForEach(Self.macPlaces, id: \.0) { name, symbol, directory in
                    let url = FileManager.default.urls(for: directory, in: .userDomainMask)[0]
                    Label(name, systemImage: symbol)
                        .selectionDisabled()
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { NSWorkspace.shared.open(url) }
                        .help("Drop files from \(model.deviceName) here to copy them to \(name). Double-click to open in Finder.")
                        .onDrop(of: [.fileURL], isTargeted: nil) { _ in
                            // Files dragged from this window: copy the selection.
                            guard model.state == .connected, !model.selection.isEmpty else { return false }
                            model.dropFromPhone(model.selectedItems, into: url)
                            return true
                        }
                }
            }
        }
        .listStyle(.sidebar)
        .environment(\.sidebarRowSize, .large)
    }
}

/// What the window shows until a phone is ready, with the one step that's missing.
struct ConnectView: View {
    let model: BrowserModel
    let problem: DeviceError?

    private static let usbHoggers = [
        "com.google.android.mtpviewer": "Android File Transfer",
        "com.apple.Image_Capture": "Image Capture",
        "com.apple.Photos": "Photos",
        "com.apple.Preview": "Preview",
    ]

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(description)
                .multilineTextAlignment(description.hasPrefix("1.") ? .leading : .center)
                .frame(maxWidth: 440)
        } actions: {
            if case .blocked(_, let blocker) = model.diagnosis, PhoneDiagnosis.connectedPhone()?.isTethering != true {
                Button("Quit \(blocker.displayName)") { model.quitBlocker(blocker) }
                    .buttonStyle(.borderedProminent)
                    .help("Quits \(blocker.displayName) (\(blocker.process), process \(blocker.pid)) so OpenSend can open the phone")
                Button("Try Again") { model.tryAgain() }
            } else {
                problemActions
            }
        }
    }

    @ViewBuilder private var problemActions: some View {
            switch problem {
            case .deviceBusy?:
                let running = NSWorkspace.shared.runningApplications.filter { Self.usbHoggers[$0.bundleIdentifier ?? ""] != nil }
                ForEach(running, id: \.processIdentifier) { app in
                    Button("Quit \(Self.usbHoggers[app.bundleIdentifier ?? ""] ?? app.localizedName ?? "App")") {
                        app.terminate()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { model.connect() }
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button("Try Again") { model.tryAgain() }
            #if DEBUG
            case .engineUnavailable?:
                Button("Open Demo Phone") { model.openDemoPhone() }
                    .buttonStyle(.borderedProminent)
            case nil:
                Button("Open Demo Phone") { model.openDemoPhone() }
                    .buttonStyle(.link)
            #else
            case .engineUnavailable?, nil:
                EmptyView()
            #endif
            default:
                Button("Try Again") { model.tryAgain() }
            }
    }

    private var title: String {
        switch model.diagnosis {
        case .blocked where PhoneDiagnosis.connectedPhone()?.isTethering == true: return "Turn off USB tethering"
        case .blocked(_, let blocker): return "\(blocker.displayName) is using your phone"
        case .chargingOnly: return "Turn on File Transfer"
        case .severalPhones: return "Connect one phone at a time"
        default: break
        }
        return switch problem {
        case nil: "Connect an Android phone"
        case .deviceLocked?: "Unlock your phone"
        case .allowAccessNeeded?: "Unlock your phone and tap Allow"
        case .deviceBusy?: "Another app is using your phone"
        case .multipleDevices?: "Connect one phone at a time"
        case .engineUnavailable?: "Phone support isn’t installed"
        default: "Can’t connect to the phone"
        }
    }

    private var symbol: String {
        switch model.diagnosis {
        case .blocked: return "exclamationmark.triangle"
        case .chargingOnly: return "bolt.batteryblock"
        default: break
        }
        return switch problem {
        case nil: "cable.connector"
        case .deviceLocked?: "lock.iphone"
        case .allowAccessNeeded?: "hand.tap"
        case .deviceBusy?: "exclamationmark.triangle"
        case .engineUnavailable?: "shippingbox"
        default: "iphone.slash"
        }
    }

    private var description: String {
        switch model.diagnosis {
        case .blocked(let phone, let blocker) where PhoneDiagnosis.connectedPhone()?.isTethering == true:
            return "USB tethering is on, so \(phone) shows up as a camera and \(blocker.displayName) takes it. On the phone, open Settings ▸ Connections ▸ Mobile Hotspot and Tethering and turn off USB tethering. Then tap the USB notification and choose Transferring files. Your files appear here automatically."
        case .blocked(let phone, let blocker):
            return "\(blocker.displayName) has claimed \(phone), and only one app can use a phone at a time. Quit it, and your files appear here automatically."
        case .chargingOnly(let phone):
            return "\(phone) is connected for charging only. On the phone, pull down the notifications, tap “Charging this device via USB” (on Samsung: “USB settings”) and under “Use USB for” choose File transfer (on Samsung: Transferring files / Android Auto). Your files appear here automatically."
        case .severalPhones(let count):
            return "\(count) phones are connected. Unplug all but one."
        default: break
        }
        return switch problem {
        case nil:
            "Plug in your phone with a USB cable and unlock it. On the phone, tap the “Charging this device via USB” notification and choose File transfer. It appears here automatically."
        case .allowAccessNeeded?:
            """
            1. Unlock your phone.
            2. If it asks “Allow access to phone data?”, tap Allow.
            3. Otherwise, pull down the notifications and tap “Charging this device via USB” (on Samsung: “USB settings”), then under “Use USB for” choose File transfer (on Samsung: Transferring files / Android Auto).
            Your files appear here as soon as you do. Try Again if they don’t.
            """
        case .deviceBusy?:
            "Quit any app that’s reading the phone, such as Android File Transfer, Image Capture, Photos or Preview."
        case .engineUnavailable?:
            "This copy of OpenSend is incomplete. Download it again from the OpenSend releases page."
        case let other?:
            other.message
        }
    }
}

// MARK: Menu commands reach the window that's in front

struct BrowserKey: FocusedValueKey {
    typealias Value = BrowserModel
}

extension FocusedValues {
    var browser: BrowserModel? {
        get { self[BrowserKey.self] }
        set { self[BrowserKey.self] = newValue }
    }
}
