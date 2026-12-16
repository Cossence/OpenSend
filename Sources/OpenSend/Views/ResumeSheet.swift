import DeviceKit
import SwiftUI

/// Shown when a phone connects and something from last time didn't finish.
/// Nothing carries on until the person chooses Resume.
struct ResumeSheet: View {
    let model: BrowserModel
    @State private var chosen: Set<UUID>
    @Environment(\.dismiss) private var dismiss

    init(model: BrowserModel) {
        self.model = model
        _chosen = State(initialValue: Set(model.resumeOffer.map(\.id)))
    }

    var body: some View {
        let tasks = model.resumeOffer
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "arrow.clockwise.circle.fill").font(.system(size: 34)).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 4) {
                    Text(tasks.count == 1 ? "1 task didn’t finish" : "\(tasks.count) tasks didn’t finish")
                        .font(.headline)
                    Text("Resuming does only what’s left: items that already arrived whole are skipped, and a file that was cut short is copied again. Nothing is deleted until its copy is complete.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            List(tasks) { task in
                Toggle(isOn: Binding(get: { chosen.contains(task.id) },
                                     set: { if $0 { chosen.insert(task.id) } else { chosen.remove(task.id) } })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(task.title).lineLimit(1)
                        Text(Self.detail(task)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
            .frame(minHeight: 90, maxHeight: 220)
            HStack {
                Button("Discard", role: .destructive) {
                    for id in chosen { model.transfers.journal.remove(id) }
                    model.resumeOffer.removeAll { chosen.contains($0.id) }
                    if model.resumeOffer.isEmpty { dismiss() }
                }
                .disabled(chosen.isEmpty)
                .help("Forget the chosen tasks. Files already copied stay where they are.")
                Spacer()
                Button("Not Now") {
                    model.resumeOffer = []
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .help("Ask again the next time this phone connects.")
                Button("Resume") {
                    model.resumeTasks(tasks.filter { chosen.contains($0.id) })
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(chosen.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    static func detail(_ task: ResumableTask) -> String {
        let when = task.started.formatted(.relative(presentation: .named))
        let reason = task.reason ?? "OpenSend quit or the phone was unplugged before it finished."
        return "Started \(when) · \(reason)"
    }
}

extension BrowserModel {
    /// Carries on the tasks the person chose, one after another in Copies.
    func resumeTasks(_ tasks: [ResumableTask]) {
        guard let device else { return }
        resumeOffer = []
        for task in tasks {
            transfers.resume(task, with: device) { [weak self] _ in
                guard let self else { return }
                // Whatever changed on the phone shows up next time each folder is opened.
                self.phoneIndex = [:]
                self.listings = [:]
                if let location = self.location { Task { await self.load(location, quietly: true) } }
            }
        }
    }
}
