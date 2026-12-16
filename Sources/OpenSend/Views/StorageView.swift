import DeviceKit
import SwiftUI
import Charts

/// The phone's Storage page, shown inside the main window (sidebar → Storage):
/// what's using space, and what can go. Laid out like macOS's Storage settings.
struct StoragePage: View {
    @Bindable var model: StorageModel
    @Namespace private var ring

    enum Section: Hashable {
        case suggestion(StorageReport.Suggestion.Kind)
        case category(StorageReport.Category)
    }

    var body: some View {
        Group {
            if model.isScanning && model.report == nil {
                ScanningView(model: model, ring: ring)
            } else if let report = model.report {
                if let open = model.openSection {
                    review(open, report)
                } else {
                    OverviewView(model: model, report: report, ring: ring) { model.openSection = $0 }
                }
            } else {
                ContentUnavailableView {
                    Label("Storage", systemImage: "chart.pie")
                } description: {
                    Text("See what’s using space on \(model.deviceName) and clean up what you don’t need.")
                } actions: {
                    Button("Analyse") { model.scan() }.buttonStyle(.borderedProminent)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The scanning ring glides and grows into the chart.
        .animation(.snappy(duration: 0.35), value: model.report == nil)
        .onAppear { if model.report == nil && !model.isScanning { model.scan() } }
    }

    @ViewBuilder private func review(_ section: Section, _ report: StorageReport) -> some View {
        let back = { model.openSection = nil }
        switch section {
        case .suggestion(let kind):
            if let s = report.suggestions.first(where: { $0.kind == kind }) {
                ReviewView(model: model, title: s.title, detail: s.detail, items: s.items, preselectAll: s.isSafe, onBack: back)
                    .id(kind)
            } else {
                VStack {
                    BackButton(action: back).frame(maxWidth: .infinity, alignment: .leading).padding()
                    ContentUnavailableView("Nothing left here", systemImage: "checkmark.circle")
                }
            }
        case .category(let category):
            ReviewView(model: model, title: category.rawValue,
                       detail: "All \(category.rawValue.lowercased()) on \(model.storage?.name ?? "the phone"), largest first.",
                       items: report.files(in: category).sorted { $0.size > $1.size }, preselectAll: false, onBack: back)
                .id(category)
        }
    }
}

private struct BackButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Label("Storage", systemImage: "chevron.left")
        }
        .buttonStyle(.borderless)
        .help("Back to Storage (⌘[)")
    }
}

extension StorageReport.Category {
    var color: Color {
        switch self {
        case .photos: .blue
        case .videos: .purple
        case .audio: .pink
        case .documents: .orange
        case .apps: .green
        case .appData: .teal
        case .archives: .brown
        case .other: .gray
        }
    }
}

private struct OverviewView: View {
    @Bindable var model: StorageModel
    let report: StorageReport
    let ring: Namespace.ID
    let open: (StoragePage.Section) -> Void
    /// What one click removes. The phone's trash starts off: it can still be restored until then.
    @State private var cleaning: Set<StorageReport.Suggestion.Kind> = [.appCaches, .thumbnails, .emptyFolders]

    private var safe: [StorageReport.Suggestion] { report.suggestions.filter { $0.isSafe && !$0.items.isEmpty } }
    private var picked: [StorageReport.Suggestion] { safe.filter { cleaning.contains($0.kind) } }
    private var used: Int64 { report.capacity - report.freeSpace }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if model.isStale { staleNote }
                header
                if !safe.isEmpty { cleanUp }
                section("Categories") { categoryTiles }
                let review = report.suggestions.filter { !$0.isSafe }
                if !review.isEmpty { section("Worth a Look") { reviewCards(review) } }
                section("Largest Folders") { folders }
                Text("“System & Apps” is space Android and apps use privately. It can’t be read or cleaned over USB file transfer.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .font(.title3)
            .padding(24)
            .frame(maxWidth: 1100)
            .frame(maxWidth: .infinity)
        }
    }

    private var staleNote: some View {
        HStack(spacing: 10) {
            if model.isScanning {
                ProgressView().controlSize(.small)
                Text("Showing the last analysis. Checking the phone again; clean-up unlocks when done.")
                Spacer()
                Button("Stop") { model.cancelScan() }
            } else {
                Text("This is an old analysis. Analyse again to clean up.")
                Spacer()
                Button("Analyse Again") { model.scan() }
            }
        }
        .foregroundStyle(.secondary)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.bold())
            content()
        }
    }

    private var slices: [(name: String, color: Color, bytes: Int64)] {
        StorageReport.Category.allCases.compactMap { c in
            guard let u = report.usage[c], u.bytes > 0 else { return nil }
            return (c.rawValue, c.color, u.bytes)
        } + [("System & Apps", Color.secondary, report.systemBytes),
             ("Available", Color.secondary.opacity(0.18), report.freeSpace)]
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 36) {
                chart
                details.frame(minWidth: 300)
            }
            VStack(spacing: 20) {
                chart
                details
            }
        }
    }

    private var chart: some View {
            Chart(slices, id: \.name) { slice in
                SectorMark(angle: .value("Size", Double(slice.bytes)), innerRadius: .ratio(0.68), angularInset: 1.5)
                    .cornerRadius(4)
                    .foregroundStyle(slice.color)
            }
            .chartLegend(.hidden)
            .frame(width: 240, height: 240)
            .matchedGeometryEffect(id: "ring", in: ring)
            .overlay {
                VStack(spacing: 2) {
                    Text(Formatting.size(report.freeSpace)).font(.system(size: 30, weight: .bold, design: .rounded))
                    Text("available").foregroundStyle(.secondary)
                }
            }
            .accessibilityLabel("\(Formatting.size(used)) used of \(Formatting.size(report.capacity))")
    }

    private var details: some View {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    if model.storages.count > 1 {
                        Picker("Storage", selection: $model.storageID) {
                            ForEach(model.storages) { Text($0.name).tag(Optional($0.id)) }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .onChange(of: model.storageID) { _, _ in model.scan() }
                    } else {
                        Text(model.storage?.name ?? "Storage").font(.largeTitle.bold())
                    }
                    Button { model.scan() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless)
                        .help("Analyse again")
                        .accessibilityLabel("Analyse again")
                }
                Text("\(Formatting.size(used)) of \(Formatting.size(report.capacity)) used")
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), alignment: .leading)], alignment: .leading, spacing: 8) {
                    ForEach(slices, id: \.name) { slice in
                        HStack(spacing: 8) {
                            Circle().fill(slice.color).frame(width: 11, height: 11)
                            Text(slice.name)
                            Text(Formatting.size(slice.bytes)).foregroundStyle(.secondary)
                        }
                    }
                }
                if !model.skippedFolders.isEmpty {
                    Text("Couldn’t read: \(model.skippedFolders.joined(separator: ", ")).")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
    }

    private var cleanUp: some View {
        let bytes = picked.reduce(Int64(0)) { $0 + $1.bytes }
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "sparkles").font(.largeTitle).foregroundStyle(.green)
                VStack(alignment: .leading) {
                    Text("Safe to Clean Up").font(.title2.bold())
                    Text("Tick what to remove. You’re asked once before anything is deleted.").foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    model.delete(picked.flatMap(\.items))
                } label: {
                    Text(model.isDeleting ? "Cleaning…" : "Clean Up \(Formatting.size(bytes))").padding(.horizontal, 8)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .controlSize(.extraLarge)
                .disabled(picked.isEmpty || model.isDeleting || model.isStale)
            }
            ForEach(safe) { s in
                HStack {
                    Toggle(isOn: Binding(get: { cleaning.contains(s.kind) },
                                         set: { if $0 { cleaning.insert(s.kind) } else { cleaning.remove(s.kind) } })) {
                        Label(s.title, systemImage: s.symbol)
                    }
                    .toggleStyle(.checkbox)
                    if s.kind == .trash {
                        Text("— files you deleted; gone for good once cleaned").font(.callout).foregroundStyle(.orange)
                    }
                    Spacer()
                    Text(s.kind == .emptyFolders ? "\(s.items.count.formatted()) folders" : Formatting.size(s.bytes))
                        .foregroundStyle(.secondary).monospacedDigit()
                    Button("Review") { open(.suggestion(s.kind)) }.controlSize(.small)
                }
                .help(s.detail)
            }
        }
        .padding(18)
        .background(.green.opacity(0.1), in: RoundedRectangle(cornerRadius: 14))
    }

    private var categoryTiles: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 12)], spacing: 12) {
            ForEach(StorageReport.Category.allCases) { c in
                if let usage = report.usage[c], usage.count > 0 {
                    card(c.rawValue, c.symbol, c.color, usage.bytes,
                         "\(usage.count.formatted()) files", share: Double(usage.bytes) / Double(max(used, 1))) {
                        open(.category(c))
                    }
                }
            }
        }
    }

    private func reviewCards(_ suggestions: [StorageReport.Suggestion]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 12)], spacing: 12) {
            ForEach(suggestions) { s in
                card(s.title, s.symbol, .orange, s.bytes, "\(s.items.count.formatted()) items", share: nil) {
                    open(.suggestion(s.kind))
                }
                .help(s.detail)
            }
        }
    }

    private func card(_ title: String, _ symbol: String, _ color: Color, _ bytes: Int64, _ count: String,
                      share: Double?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: symbol).font(.title).foregroundStyle(color)
                        .frame(width: 44, height: 44)
                        .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                }
                Text(title).lineLimit(1)
                Text(Formatting.size(bytes)).font(.system(size: 22, weight: .semibold, design: .rounded))
                Text(count).font(.callout).foregroundStyle(.secondary)
                if let share {
                    ProgressView(value: min(share, 1)).tint(color)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var folders: some View {
        VStack(alignment: .leading, spacing: 8) {
            OutlineGroup(report.root.children.prefix(15).map { $0 }, children: \.childrenOrNil) { node in
                HStack {
                    Image(systemName: "folder.fill").foregroundStyle(.tint)
                    Text(node.name).lineLimit(1)
                    Spacer()
                    ProgressView(value: min(Double(node.bytes) / Double(max(report.root.bytes, 1)), 1))
                        .frame(minWidth: 40, maxWidth: 180)
                    Text(Formatting.size(node.bytes)).monospacedDigit().foregroundStyle(.secondary)
                        .frame(width: 100, alignment: .trailing)
                }
                .padding(.vertical, 2)
                .contextMenu {
                    Button("Show in \(model.deviceName) Window") { model.showInBrowser(node.path) }
                }
            }
        }
    }
}

/// A list of files to review, tick and delete, like macOS's "Review Files".
private struct ReviewView: View {
    let model: StorageModel
    let title: String
    let detail: String
    let items: [DeviceItem]
    let preselectAll: Bool
    let onBack: () -> Void
    @State private var checked: Set<DeviceItem.ID> = []
    @State private var sortOrder = [KeyPathComparator(\DeviceItem.size, order: .reverse)]
    @State private var selection: Set<DeviceItem.ID> = []
    @State private var search = ""
    @State private var kind: ReviewKind = .all
    @State private var minSize: Int64 = 0
    @State private var age: ReviewAge = .any
    @State private var folder: String?

    private var chosen: [DeviceItem] { items.filter { checked.contains($0.id) } }

    /// What's shown after search and filters, in the chosen order.
    private var shown: [DeviceItem] {
        items.filter { item in
            (search.isEmpty || item.name.localizedCaseInsensitiveContains(search) || item.path.localizedCaseInsensitiveContains(search))
                && kind.matches(item) && item.size >= minSize && age.matches(item)
        }
        .sorted(using: sortOrder)
    }

    private var filtering: Bool { !search.isEmpty || kind != .all || minSize > 0 || age != .any }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    BackButton(action: onBack)
                    Text(title).font(.title2.bold())
                    Text(detail).foregroundStyle(.secondary).lineLimit(2).help(detail)
                }
                Spacer()
            }
            .padding()
            filterBar
            Divider()
            let shown = self.shown
            Group {
                switch model.browser?.viewMode ?? .list {
                case .icons: iconGrid(shown)
                case .list: table(shown)
                case .columns: columns(shown)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack {
                    selectMenu(shown)
                    Spacer()
                    selectedCount
                    actionButtons
                }
                VStack(spacing: 8) {
                    HStack {
                        selectMenu(shown)
                        Spacer()
                        selectedCount
                    }
                    HStack {
                        Spacer()
                        actionButtons
                    }
                }
            }
            .padding(10)
        }
        .onAppear { checked = preselectAll ? Set(items.map(\.id)) : [] }
        .onChange(of: items.map(\.id)) { _, ids in checked.formIntersection(ids) }
    }
}

private extension ReviewView {
    func table(_ shown: [DeviceItem]) -> some View {
            Table(shown, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("") { (item: DeviceItem) in
                    Toggle("", isOn: Binding(
                        get: { checked.contains(item.id) },
                        set: { on in if on { checked.insert(item.id) } else { checked.remove(item.id) } }
                    ))
                    .labelsHidden()
                    .accessibilityLabel("Include \(item.name)")
                }
                .width(24)
                TableColumn("Name", value: \.name, comparator: .localizedStandard) { item in
                    HStack(spacing: 6) {
                        Image(nsImage: FileIcons.icon(for: item)).resizable().frame(width: 16, height: 16)
                        Text(item.name).lineLimit(1).truncationMode(.middle)
                    }
                }
                TableColumn("Kind", value: \.kindName) { item in
                    Text(item.kindName).foregroundStyle(.secondary)
                }
                .width(min: 60, ideal: 80)
                TableColumn("Size", value: \.size) { item in
                    Text(Formatting.size(item.size)).monospacedDigit().foregroundStyle(.secondary)
                }
                .width(min: 70, ideal: 80)
                TableColumn("Modified", value: \.sortDate) { item in
                    Text(Formatting.date(item.modified)).foregroundStyle(.secondary)
                }
                .width(min: 110, ideal: 140)
                TableColumn("Where", value: \.path) { item in
                    Text(item.parentPath).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
            }
            .contextMenu(forSelectionType: DeviceItem.ID.self) { ids in
                if let id = ids.first, let item = items.first(where: { $0.id == id }) {
                    itemMenu(item, ids: ids, shown: shown)
                }
            }
    }

    @ViewBuilder func itemMenu(_ item: DeviceItem, ids: Set<DeviceItem.ID>, shown: [DeviceItem]) -> some View {
        Button("Show in \(model.deviceName) Window") { model.showInBrowser(item.parentPath) }
        Divider()
        Button("Select Everything in “\(DevicePath.name(of: item.parentPath))”") {
            checked.formUnion(shown.filter { $0.parentPath == item.parentPath }.map(\.id))
        }
        Button("Select All \(item.kindName) Files") {
            checked.formUnion(shown.filter { $0.kindName == item.kindName }.map(\.id))
        }
        Divider()
        Button(ids.isSubset(of: checked) ? "Don’t Include" : "Include") {
            if ids.isSubset(of: checked) { checked.subtract(ids) } else { checked.formUnion(ids) }
        }
    }

    func selectMenu(_ shown: [DeviceItem]) -> some View {
                Menu("Select") {
                    Button(filtering ? "All Shown (\(shown.count))" : "All") { checked.formUnion(shown.map(\.id)) }
                    Button("None") { checked = [] }
                    Button("Invert") { checked = Set(shown.map(\.id)).subtracting(checked) }
                    Divider()
                    Button("Larger than 100 MB") { checked.formUnion(shown.filter { $0.size >= 100_000_000 }.map(\.id)) }
                    Button("Older than a Year") { checked.formUnion(shown.filter { ReviewAge.year.matches($0) }.map(\.id)) }
                    Button("Sent Files (WhatsApp, Telegram…)") {
                        checked.formUnion(shown.filter { $0.path.contains("/Sent") }.map(\.id))
                    }
                    Button("Duplicates (same name and size, keeps one)") {
                        var seen = Set<String>()
                        for item in shown.sorted(by: { $0.sortDate < $1.sortDate }) {
                            let key = "\(item.name.lowercased())|\(item.size)"
                            if !seen.insert(key).inserted { checked.insert(item.id) }
                        }
                    }
                }
                .fixedSize()
    }

    var selectedCount: some View {
        Text("\(chosen.count.formatted()) of \(items.count.formatted()) selected · \(Formatting.size(chosen.reduce(0) { $0 + $1.size }))")
            .foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
    }

    @ViewBuilder var actionButtons: some View {
        Button("Copy to Mac, Then Delete…") { model.backUpThenDelete(chosen) }
            .disabled(chosen.isEmpty || model.isDeleting || model.isStale)
        Button("Delete…", role: .destructive) { model.delete(chosen) }
            .disabled(chosen.isEmpty || model.isDeleting || model.isStale)
            .keyboardShortcut(.delete, modifiers: .command)
    }

    func toggle(_ item: DeviceItem) {
        if checked.contains(item.id) { checked.remove(item.id) } else { checked.insert(item.id) }
    }

    func checkbox(_ item: DeviceItem) -> some View {
        Toggle("", isOn: Binding(get: { checked.contains(item.id) },
                                 set: { on in if on { checked.insert(item.id) } else { checked.remove(item.id) } }))
            .labelsHidden()
            .accessibilityLabel("Include \(item.name)")
    }

    func iconGrid(_ shown: [DeviceItem]) -> some View {
        let size = model.browser?.iconSize ?? 64
        let width = max(size + 24, 96)
        return ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: width), spacing: 8, alignment: .top)], spacing: 14) {
                ForEach(shown) { item in
                    VStack(spacing: 4) {
                        ZStack(alignment: .topLeading) {
                            Group {
                                if let browser = model.browser {
                                    ItemIcon(model: browser, item: item, size: size)
                                }
                            }
                            .padding(4)
                            .background(checked.contains(item.id) ? Color.primary.opacity(0.12) : .clear,
                                        in: RoundedRectangle(cornerRadius: 6))
                            .frame(maxWidth: .infinity)
                            checkbox(item)
                        }
                        Text(item.name).font(.system(size: 11)).lineLimit(2).truncationMode(.middle)
                            .multilineTextAlignment(.center)
                        Text(Formatting.size(item.size)).font(.system(size: 10)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .frame(width: width)
                    .contentShape(Rectangle())
                    .onTapGesture { toggle(item) }
                    .help(item.path)
                    .contextMenu { itemMenu(item, ids: [item.id], shown: shown) }
                }
            }
            .padding()
        }
    }

    /// Folders on the left (biggest first), the chosen folder's files on the right.
    func columns(_ shown: [DeviceItem]) -> some View {
        let groups = Dictionary(grouping: shown, by: \.parentPath)
        let folders = groups.keys.sorted {
            groups[$0]!.reduce(0) { $0 + $1.size } > groups[$1]!.reduce(0) { $0 + $1.size }
        }
        let current = folder.flatMap { groups[$0] == nil ? nil : $0 } ?? folders.first
        return HStack(spacing: 0) {
            List(folders, id: \.self, selection: $folder) { path in
                HStack {
                    Image(systemName: "folder.fill").foregroundStyle(.tint)
                    Text(DevicePath.name(of: path)).lineLimit(1)
                    Spacer()
                    Text(Formatting.size(groups[path]!.reduce(0) { $0 + $1.size }))
                        .foregroundStyle(.secondary).monospacedDigit()
                }
                .help(path)
            }
            .frame(width: 280)
            Divider()
            List(current.flatMap { groups[$0] } ?? [], selection: $selection) { item in
                HStack {
                    checkbox(item)
                    Image(nsImage: FileIcons.icon(for: item)).resizable().frame(width: 16, height: 16)
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(Formatting.size(item.size)).foregroundStyle(.secondary).monospacedDigit()
                }
                .contextMenu { itemMenu(item, ids: [item.id], shown: shown) }
            }
        }
    }

    var kindPicker: some View {
        Picker("Kind", selection: $kind) {
            ForEach(ReviewKind.allCases) { k in
                Text(k == .all ? "All" : "\(k.rawValue) (\(items.filter(k.matches).count))").tag(k)
            }
        }
        .labelsHidden()
    }

    /// One row when there's room, two in a narrow window.
    var filterBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                kindPicker.pickerStyle(.segmented).fixedSize()
                sizeAndAge
                Spacer()
                searchRow
            }
            HStack(spacing: 10) {
                kindPicker.pickerStyle(.menu).fixedSize()
                sizeAndAge
                Spacer()
                searchRow
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    kindPicker.pickerStyle(.menu)
                    sizeAndAge
                }
                searchRow
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    @ViewBuilder var sizeAndAge: some View {
        Picker("Size", selection: $minSize) {
            Text("Any Size").tag(Int64(0))
            Text("Over 10 MB").tag(Int64(10_000_000))
            Text("Over 100 MB").tag(Int64(100_000_000))
            Text("Over 1 GB").tag(Int64(1_000_000_000))
        }
        .labelsHidden()
        Picker("Age", selection: $age) {
            ForEach(ReviewAge.allCases) { Text($0.rawValue).tag($0) }
        }
        .labelsHidden()
    }

    var searchRow: some View {
        HStack(spacing: 10) {
            if filtering {
                Text("\(shown.count.formatted()) shown").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                Button("Clear Filters") { search = ""; kind = .all; minSize = 0; age = .any }
                    .controlSize(.small)
            }
            TextField("Filter by name or folder", text: $search)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 120, maxWidth: 200)
        }
    }
}

enum ReviewKind: String, CaseIterable, Identifiable {
    case all = "All", videos = "Videos", images = "Images", documents = "Documents", audio = "Audio", apps = "Apps", other = "Other"
    var id: String { rawValue }

    func matches(_ item: DeviceItem) -> Bool {
        self == .all || Self.of(item) == self
    }

    static func of(_ item: DeviceItem) -> ReviewKind {
        let ext = (item.name as NSString).pathExtension.lowercased()
        switch ext {
        case "mp4", "mov", "mkv", "3gp", "webm", "avi", "m4v": return .videos
        case "jpg", "jpeg", "png", "heic", "heif", "webp", "gif", "dng", "raw", "bmp": return .images
        case "pdf", "doc", "docx", "ppt", "pptx", "xls", "xlsx", "txt", "csv", "zip", "rar", "7z", "odt", "pages", "key", "numbers": return .documents
        case "mp3", "m4a", "aac", "opus", "ogg", "wav", "flac", "amr": return .audio
        case "apk", "apks", "xapk", "obb": return .apps
        default: return .other
        }
    }
}

enum ReviewAge: String, CaseIterable, Identifiable {
    case any = "Any Date", month = "Older than a Month", sixMonths = "Older than 6 Months", year = "Older than a Year", twoYears = "Older than 2 Years"
    var id: String { rawValue }

    func matches(_ item: DeviceItem) -> Bool {
        let days: Double
        switch self {
        case .any: return true
        case .month: days = 30
        case .sixMonths: days = 182
        case .year: days = 365
        case .twoYears: days = 730
        }
        guard let date = item.modified else { return false }
        return date < Date().addingTimeInterval(-days * 86_400)
    }
}

extension DeviceItem {
    /// "Video", "PDF", "APK"…, for the review list's Kind column.
    var kindName: String {
        let ext = (name as NSString).pathExtension
        switch ReviewKind.of(self) {
        case .videos: return "Video"
        case .images: return "Image"
        case .audio: return "Audio"
        case .apps: return "App"
        case .documents: return ext.isEmpty ? "Document" : ext.uppercased()
        default: return ext.isEmpty ? "File" : ext.uppercased()
        }
    }
}

/// The scanning screen: a storage ring filled in from the phone's own totals
/// straight away, with categories counting up as files are found.
private struct ScanningView: View {
    let model: StorageModel
    let ring: Namespace.ID

    private struct Segment: Identifiable {
        let id: String
        let start: Double
        let end: Double
        let color: Color
    }

    var body: some View {
        let capacity = Double(max(model.storage?.capacity ?? 1, 1))
        let used = Double((model.storage?.capacity ?? 0) - (model.storage?.freeSpace ?? 0))
        VStack(spacing: 26) {
            ZStack {
                Circle().stroke(Color(nsColor: .quaternaryLabelColor), lineWidth: 16)
                ForEach(segments(capacity: capacity, used: used)) { seg in
                    Circle()
                        .trim(from: seg.start, to: seg.end)
                        .stroke(seg.color, style: StrokeStyle(lineWidth: 16))
                        .rotationEffect(.degrees(-90))
                }
                // A soft sweep goes round while the phone is being read.
                TimelineView(.animation) { context in
                    let angle = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2) * 180
                    Circle()
                        .trim(from: 0, to: 0.18)
                        .stroke(AngularGradient(colors: [.clear, .white.opacity(0.55)], center: .center,
                                                startAngle: .degrees(0), endAngle: .degrees(65)),
                                style: StrokeStyle(lineWidth: 16, lineCap: .round))
                        .rotationEffect(.degrees(angle - 90))
                        .blendMode(.plusLighter)
                }
                VStack(spacing: 2) {
                    Text(Formatting.size(Int64(used)))
                        .font(.system(size: 30, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text("used of \(Formatting.size(Int64(capacity)))")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 210, height: 210)
            .matchedGeometryEffect(id: "ring", in: ring)
            .accessibilityElement()
            .accessibilityLabel("Analysing storage. \(Formatting.size(Int64(used))) used of \(Formatting.size(Int64(capacity))).")

            // Shown only once there's something in them (the folder-by-folder
            // scan fills them as it goes; the one-request scan all at once).
            if model.liveReport != nil {
                categories
                    .frame(maxWidth: 520)
                    .transition(.opacity)
            }

            VStack(spacing: 10) {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(status(now: context.date))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .contentTransition(.numericText())
                    }
                }
                if model.progress.total > 0 {
                    ProgressView(value: Double(model.progress.done), total: Double(model.progress.total))
                        .frame(width: 260)
                }
                Button("Stop") { model.cancelScan() }
                    .controlSize(.large)
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(.smooth, value: model.filesFound)
    }

    @ViewBuilder private var categories: some View {
        let usage = model.liveReport?.usage ?? [:]
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 10) {
            ForEach(StorageReport.Category.allCases) { c in
                HStack(spacing: 8) {
                    Image(systemName: c.symbol)
                        .foregroundStyle(c.color)
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(c.rawValue).font(.callout)
                        Text(usage[c].map { Formatting.size($0.bytes) } ?? "—")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .contentTransition(.numericText())
                    }
                }
                .opacity(usage[c] == nil ? 0.45 : 1)
            }
        }
    }

    private func segments(capacity: Double, used: Double) -> [Segment] {
        var result: [Segment] = []
        var position = 0.0
        if let report = model.liveReport {
            for c in StorageReport.Category.allCases {
                guard let bytes = report.usage[c]?.bytes, bytes > 0 else { continue }
                let end = min(1, position + Double(bytes) / capacity)
                result.append(Segment(id: c.rawValue, start: position, end: end, color: c.color))
                position = end
            }
        }
        // Space in use that hasn't been sorted into a category (yet).
        let usedEnd = min(1, used / capacity)
        if usedEnd > position {
            result.append(Segment(id: "rest", start: position, end: usedEnd, color: .secondary.opacity(0.45)))
        }
        return result
    }

    private func status(now: Date) -> String {
        let seconds = Int(now.timeIntervalSince(model.scanStarted))
        let found = model.filesFound > 0 ? " · \(model.filesFound.formatted()) items" : ""
        if model.progress.total > 0, !model.progress.folder.isEmpty {
            return "Reading \(model.progress.folder)\(found)"
        }
        return "Reading every file on \(model.storage?.name ?? "the phone")… \(seconds) s"
    }
}
