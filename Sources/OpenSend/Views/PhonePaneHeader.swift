import DeviceKit
import SwiftUI

/// The phone side's header in side-by-side view, built like the Mac side's:
/// back, enclosing folder, a location menu and the view switcher. Both panes
/// then carry their own controls, and the toolbar holds only window-wide ones.
struct PhonePaneHeader: View {
    @Bindable var model: BrowserModel

    var body: some View {
        HStack(spacing: 6) {
            Button { model.goBack() } label: { Image(systemName: "chevron.left") }
                .disabled(!model.canGoBack)
                .accessibilityLabel("Back")
                .help("Back")
            Button { model.goUp() } label: { Image(systemName: "chevron.up") }
                .disabled(!model.canGoUp)
                .accessibilityLabel("Enclosing folder")
                .help("Enclosing folder")
            Menu {
                if let location = model.location {
                    ForEach(DevicePath.ancestry(of: location.path).dropLast().reversed(), id: \.self) { path in
                        Button {
                            Task { await model.go(to: Location(storage: location.storage, path: path)) }
                        } label: {
                            Label(path == "/" ? storageName : DevicePath.name(of: path),
                                  systemImage: path == "/" ? "internaldrive" : "folder")
                        }
                    }
                }
            } label: {
                Label {
                    Text(model.title).fontWeight(.semibold)
                } icon: {
                    Image(systemName: model.location?.path == "/" ? "internaldrive" : "folder.fill")
                        .foregroundStyle(Color.accentColor)
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            Spacer()
            Picker("View", selection: $model.viewMode) {
                ForEach(ViewMode.allCases) { m in
                    Image(systemName: m.symbol).help("Show \(m.title)").tag(m)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            .help("Change the item view")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 10)
        .frame(height: 30)
    }

    private var storageName: String {
        model.storages.first { $0.id == model.location?.storage }?.name ?? "Phone"
    }
}
