import DeviceKit
import SwiftUI

/// Finder's path bar: device › storage › folders, each one clickable.
struct PathBar: View {
    let model: BrowserModel

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "iphone.gen3").foregroundStyle(.secondary)
            Text(model.deviceName)
            if let location = model.location {
                ForEach(DevicePath.ancestry(of: location.path), id: \.self) { path in
                    Image(systemName: "chevron.compact.right").foregroundStyle(.tertiary)
                    Button {
                        model.goToFolder(path)
                    } label: {
                        Label(path == "/" ? (model.currentStorage?.name ?? "Storage") : DevicePath.name(of: path),
                              systemImage: path == "/" ? (model.currentStorage?.isRemovable == true ? "sdcard" : "internaldrive") : "folder.fill")
                            .labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(.plain)
                    .dropDestination(for: URL.self) { urls, _ in
                        model.dropOnPhone(urls, into: path)
                        return true
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 11))
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(height: 22)
    }
}

/// Finder's status bar: item count, space available, and the icon size slider.
struct StatusBar: View {
    @Bindable var model: BrowserModel

    var body: some View {
        HStack {
            Spacer()
            if model.isLoading {
                ProgressView().controlSize(.mini)
            }
            Text(summary)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .overlay(alignment: .trailing) {
            if model.viewMode == .icons {
                Slider(value: $model.iconSize, in: 16...256)
                    .controlSize(.mini)
                    .frame(width: 90)
                    .padding(.trailing, 12)
                    .accessibilityLabel("Icon size")
            }
        }
        .frame(height: 24)
    }

    private var summary: String {
        let count = model.visibleItems.count
        var text = model.selection.isEmpty ? Formatting.itemCount(count) : "\(model.selection.count) of \(count) selected"
        if let storage = model.currentStorage, storage.capacity > 0 {
            text += ", \(Formatting.size(storage.freeSpace)) available"
        }
        return text
    }
}

/// The toolbar button for copies in progress, like Safari's downloads button.
/// The list opens only when asked (here or from the corner badge).
struct TransfersButton: View {
    @Bindable var center: TransferCenter
    /// Called when the list is opened (retires its tip).
    var onOpen: () -> Void = {}

    var body: some View {
        Button {
            center.showingList.toggle()
        } label: {
            Label {
                Text("Copies")
            } icon: {
                if let fraction = center.overallFraction {
                    ProgressView(value: fraction)
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                } else {
                    Image(systemName: center.activeJobs.isEmpty ? "arrow.up.arrow.down.circle" : "arrow.up.arrow.down.circle.fill")
                }
            }
        }
        .help("Show copies")
        .accessibilityLabel("Copies")
        .popover(isPresented: $center.showingList, arrowEdge: .bottom) {
            TransfersList(center: center)
        }
        .onChange(of: center.showingList) { _, open in if open { onOpen() } }
    }
}

/// A small badge in the window's bottom-right corner while copies run:
/// what's copying, how far along, time left. Click it for the full list.
struct CopiesCornerBadge: View {
    let center: TransferCenter

    var body: some View {
        if let job = center.jobs.first(where: { $0.state == .running }) ?? center.activeJobs.first, !center.showingList {
            Button { center.showingList = true } label: {
                HStack(spacing: 10) {
                    ProgressView(value: center.overallFraction ?? 0)
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(job.title).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                        Text(badgeDetail(job)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: 240, alignment: .leading)
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.08)))
                .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
            }
            .buttonStyle(.plain)
            .help("Show all copies")
            .transition(.move(edge: .trailing).combined(with: .opacity))
        }
    }

    private func badgeDetail(_ job: TransferJob) -> String {
        var text = job.detail
        let waiting = center.activeJobs.count - 1
        if waiting > 0 { text = "\(waiting) more waiting · " + text }
        return text
    }
}

private struct TransfersList: View {
    let center: TransferCenter

    var body: some View {
        let active = center.jobs.filter { $0.isActive }
        let paused = center.jobs.filter { $0.state == .paused }
        let done = center.jobs.filter { !$0.isActive && $0.state != .paused }
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Copies").font(.headline)
                    Text(center.summary ?? (paused.isEmpty ? "Nothing copying" : "\(paused.count) paused"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if active.contains(where: { $0.canPause }) {
                    Button("Pause All") { active.forEach { $0.pause() } }
                        .controlSize(.small)
                        .help("Pauses every copy after the file in progress. Continue carries on later, even after quitting.")
                }
                if paused.count > 1 {
                    Button("Continue All") { paused.forEach { center.continueJob($0) } }
                        .controlSize(.small)
                }
                if active.count > 1 {
                    Button("Stop All") { center.stopAll() }
                        .controlSize(.small)
                        .help("Stops every copy. The file being copied finishes first.")
                }
                Button("Clear") { center.clearFinished() }
                    .controlSize(.small)
                    .disabled(done.isEmpty)
                    .help("Removes finished copies from this list")
            }
            .padding(12)
            Divider()
            if center.jobs.isEmpty {
                Text("No copies yet")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        section("In Progress", active)
                        section("Paused", paused)
                        section("Finished", done)
                    }
                }
                .frame(maxHeight: 420)
            }
        }
        .frame(width: 420)
    }

    @ViewBuilder private func section(_ title: String, _ jobs: [TransferJob]) -> some View {
        if !jobs.isEmpty {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 2)
            ForEach(jobs) { job in
                TransferRow(job: job, center: center)
                Divider().padding(.leading, 48)
            }
        }
    }
}

private struct TransferRow: View {
    let job: TransferJob
    let center: TransferCenter

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(color)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 4) {
                Text(job.title).lineLimit(2)
                if job.state == .running || job.state == .paused {
                    if let fraction = job.progress?.fraction {
                        ProgressView(value: fraction).progressViewStyle(.linear)
                            .tint(job.state == .paused ? .secondary : .accentColor)
                    } else if job.state == .running {
                        ProgressView().progressViewStyle(.linear) // still counting files
                    }
                    if job.state == .running, let name = job.progress?.currentFileName, !name.isEmpty, !job.stopping {
                        Text(name).font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                    }
                }
                Text(job.detail)
                    .font(.caption)
                    .foregroundStyle(failed ? Color.red : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                if job.canPause {
                    rowButton("pause.circle.fill", "Pause. The file being copied finishes first; Continue carries on later.") { job.pause() }
                }
                if job.isActive {
                    rowButton("xmark.circle.fill", job.state == .running ? "Stop. The file being copied finishes first." : "Remove from queue") { job.cancel() }
                        .disabled(job.stopping)
                } else if job.state == .paused {
                    rowButton("play.circle.fill", "Continue: copies only what’s left") { center.continueJob(job) }
                } else if job.canRetry {
                    rowButton("arrow.clockwise.circle.fill", "Try Again: copies only what’s still missing") { job.retry?() }
                }
                if !job.results.isEmpty, !job.isActive {
                    rowButton("magnifyingglass.circle.fill", "Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting(job.results)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private func rowButton(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help.components(separatedBy: ".").first ?? help)
    }

    private var icon: String {
        switch job.state {
        case .finished: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.circle.fill"
        case .paused: return "pause.circle"
        case .cancelled: return "stop.circle"
        default: return job.toMac ? "arrow.down.circle" : "arrow.up.circle"
        }
    }

    private var color: Color {
        switch job.state {
        case .finished: return .green
        case .failed: return .red
        case .paused, .cancelled: return .secondary
        default: return .accentColor
        }
    }

    private var failed: Bool {
        if case .failed = job.state { return true }
        return false
    }
}
