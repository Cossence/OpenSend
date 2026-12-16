import DeviceKit
import SwiftUI

/// "Move to…": pick a folder on the phone. Moves happen on the phone itself,
/// so even large videos move instantly.
struct MoveToFolderSheet: View {
    let model: BrowserModel
    let items: [DeviceItem]
    @Environment(\.dismiss) private var dismiss
    @State private var path = "/"
    @State private var folders: [DeviceItem] = []
    @State private var loading = false
    @State private var error: String?

    private var storage: UInt32 { items.first?.storageID ?? 0 }
    private var storageName: String { model.storages.first { $0.id == storage }?.name ?? "Phone" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(items.count == 1 ? "Move “\(items[0].name)” to:" : "Move \(items.count) items to:")
                .font(.headline)
            // Breadcrumbs
            HStack(spacing: 2) {
                ForEach(DevicePath.ancestry(of: path), id: \.self) { crumb in
                    if crumb != "/" { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
                    Button(crumb == "/" ? storageName : DevicePath.name(of: crumb)) { open(crumb) }
                        .buttonStyle(.link)
                        .lineLimit(1)
                }
                Spacer()
            }
            List {
                if loading {
                    ProgressView().frame(maxWidth: .infinity)
                } else if let error {
                    Text(error).foregroundStyle(.secondary)
                } else if folders.isEmpty {
                    Text("No folders inside").foregroundStyle(.secondary)
                }
                ForEach(folders) { folder in
                    let moving = items.contains { $0.isFolder && (folder.path == $0.path || folder.path.hasPrefix($0.path + "/")) }
                    Label(folder.name, systemImage: "folder.fill")
                        .foregroundStyle(moving ? .secondary : .primary)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { if !moving { open(folder.path) } }
                        .onTapGesture { if !moving { open(folder.path) } }
                        .help(moving ? "A folder can’t be moved into itself" : folder.path)
                }
            }
            .frame(height: 260)
            .listStyle(.bordered)
            HStack {
                Text(reason ?? " ").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Move Here") {
                    model.move(items, into: path)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(reason != nil)
            }
        }
        .padding(20)
        .frame(width: 460)
        .task { open(model.location?.path ?? "/") }
    }

    /// Why "Move Here" is off, if it is.
    private var reason: String? {
        do {
            return try MovePlan.itemsToMove(items, into: path).isEmpty ? "Already in this folder" : nil
        } catch {
            return "A folder can’t be moved into itself"
        }
    }

    private func open(_ folder: String) {
        path = folder
        loading = true
        error = nil
        Task {
            defer { loading = false }
            do {
                let list = try await model.device?.contents(of: folder, storage: storage) ?? []
                guard path == folder else { return }
                folders = list.filter { $0.isFolder && (model.showHiddenFiles || !$0.isHidden) }
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            } catch {
                self.error = (error as? DeviceError)?.message ?? error.localizedDescription
                folders = []
            }
        }
    }
}
