import Observation
import SwiftUI
import TipKit

/// First-run tips that point out what the toolbar buttons do, in macOS's own
/// tip balloons. On first use they appear one at a time: the next shows once
/// the previous is closed or its feature is used. Each shows once, ever
/// (TipKit remembers), stops by itself if ignored, and comes back only through
/// Help → Show Tips Again.
enum FeatureTips {
    /// Which tip is showing: 0 side by side, 1 storage, 2 back up, 3 copies,
    /// 4 done: the same order as the toolbar buttons.
    @Parameter static var step: Int = 0
    @Parameter static var connected: Bool = false

    static func configure() {
        try? Tips.configure([.displayFrequency(.immediate)])
    }

    /// Advances to the next tip once this one is closed, used or has stopped showing.
    @MainActor static func follow(_ tip: some Tip, index: Int) async {
        for await status in tip.statusUpdates {
            if case .invalidated = status, step == index { step = index + 1 }
        }
    }

    /// The ✕ on a tour tip moves on to the next one too.
    @MainActor static func closed(_ id: String) {
        for (index, prefix) in ["sideBySide-", "storage-", "backup-", "copies-"].enumerated() where id.hasPrefix(prefix) {
            step = max(step, index + 1)
        }
    }

    /// Help → Show Tips Again: new tips with fresh ids, from the first one.
    @MainActor static func showAgain() {
        TipsState.shared.generation += 1
        step = 0
    }
}

/// Which set of tips is current. Bumped by "Show Tips Again"; TipKit treats
/// tips with new ids as never seen.
@MainActor @Observable
final class TipsState {
    static let shared = TipsState()
    var generation = UserDefaults.standard.integer(forKey: "tipsGeneration") {
        didSet { UserDefaults.standard.set(generation, forKey: "tipsGeneration") }
    }
}

/// Shared by every tip: if ignored, a tip stops after showing three times.
private let tipOptions: [TipOption] = [Tips.MaxDisplayCount(3)]

/// The tip's own button: "Next Tip" moves on, "Done" on the last one.
enum TipButton {
    static let next = "next"
    /// Closes this tip and shows the next one straight away (not waiting for
    /// TipKit's status updates, which don't always arrive for popover tips).
    @MainActor static func handle(_ tip: some Tip, next: Int? = nil) -> (Tips.Action) -> Void {
        { _ in
            tip.invalidate(reason: .actionPerformed)
            if let next { FeatureTips.step = max(FeatureTips.step, next) }
        }
    }
}

struct SideBySideTip: Tip {
    var generation = 0
    var id: String { "sideBySide-\(generation)" }
    var title: Text { Text("Show a Mac folder side by side") }
    var message: Text? { Text("Drag files between your phone and your Mac, both ways.  ·  Tip 1 of 4") }
    var image: Image? { Image(systemName: "rectangle.split.2x1") }
    var options: [TipOption] { tipOptions }
    var actions: [Action] { [Action(id: TipButton.next, title: "Next Tip")] }
    var rules: [Rule] {
        #Rule(FeatureTips.$connected) { $0 }
        #Rule(FeatureTips.$step) { $0 == 0 }
    }
}

struct StorageTip: Tip {
    var generation = 0
    var id: String { "storage-\(generation)" }
    var title: Text { Text("See what’s filling your phone") }
    var message: Text? { Text("Find caches, deleted items, duplicates and large files, and clean them up.  ·  Tip 2 of 4") }
    var image: Image? { Image(systemName: "chart.pie") }
    var options: [TipOption] { tipOptions }
    var actions: [Action] { [Action(id: TipButton.next, title: "Next Tip")] }
    var rules: [Rule] {
        #Rule(FeatureTips.$connected) { $0 }
        #Rule(FeatureTips.$step) { $0 == 1 }
    }
}

struct CopiesTip: Tip {
    var generation = 0
    var id: String { "copies-\(generation)" }
    var title: Text { Text("Follow your copies") }
    var message: Text? { Text("Progress, time left and finished copies are here. Copies keep going while you browse.  ·  Tip 4 of 4") }
    var image: Image? { Image(systemName: "arrow.up.arrow.down.circle") }
    var options: [TipOption] { tipOptions }
    var actions: [Action] { [Action(id: TipButton.next, title: "Done")] }
    var rules: [Rule] {
        #Rule(FeatureTips.$connected) { $0 }
        #Rule(FeatureTips.$step) { $0 == 3 }
    }
}

// MARK: Tips for the right moment (after the first-run tour)

extension FeatureTips {
    /// A photo folder (DCIM, Camera, Pictures) was opened.
    @Parameter static var openedPhotos: Bool = false
    /// The phone is connected at USB 2.0 speed or slower.
    @Parameter static var slowCable: Bool = false
    /// A big copy to the Mac finished, adb is installed and faster copies are off.
    @Parameter static var bigCopyCouldBeFaster: Bool = false
}

struct BackupTip: Tip {
    var generation = 0
    var id: String { "backup-\(generation)" }
    var title: Text { Text("Back up only the new photos") }
    var message: Text? { Text("Copies new photos and videos to your Mac in one click, with their dates and folders. Run it again any time; it carries on where it left off.  ·  Tip 3 of 4") }
    var image: Image? { Image(systemName: "photo.badge.arrow.down") }
    var options: [TipOption] { [Tips.MaxDisplayCount(3)] }
    var actions: [Action] { [Action(id: "backup", title: "Back Up Now"), Action(id: TipButton.next, title: "Next Tip")] }
    var rules: [Rule] {
        #Rule(FeatureTips.$connected) { $0 }
        #Rule(FeatureTips.$step) { $0 == 2 }
    }
}

struct SlowCableTip: Tip {
    var generation = 0
    var id: String { "slowCable-\(generation)" }
    var title: Text { Text("Your cable is slowing copies down") }
    var message: Text? { Text("The phone is connected at USB 2.0 speed, about 25–40 MB/s. A USB 3 cable in a USB 3 port can be several times faster, if the phone supports it.") }
    var image: Image? { Image(systemName: "cable.connector") }
    var options: [TipOption] { [Tips.MaxDisplayCount(2)] }
    var actions: [Action] { [Action(id: "speed", title: "Test Connection Speed")] }
    var rules: [Rule] {
        #Rule(FeatureTips.$connected) { $0 }
        #Rule(FeatureTips.$step) { $0 >= 4 }
        #Rule(FeatureTips.$slowCable) { $0 }
    }
}

struct FasterCopiesTip: Tip {
    var generation = 0
    var id: String { "fasterCopies-\(generation)" }
    var title: Text { Text("Copy faster with USB debugging") }
    var message: Text? { Text("Big copies to your Mac can be quicker over adb. Turn on USB debugging in the phone’s Developer options, then turn on Faster copies in Settings.") }
    var image: Image? { Image(systemName: "hare") }
    var options: [TipOption] { [Tips.MaxDisplayCount(2)] }
    var actions: [Action] { [Action(id: "settings", title: "Open Settings")] }
    var rules: [Rule] {
        #Rule(FeatureTips.$connected) { $0 }
        #Rule(FeatureTips.$step) { $0 >= 4 }
        #Rule(FeatureTips.$bigCopyCouldBeFaster) { $0 }
    }
}

/// macOS's tip layout, with a close button that never shows a focus square
/// (the system one gets keyboard focus as the balloon opens).
struct MacTipStyle: TipViewStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                configuration.image?
                    .font(.system(size: 30))
                    .foregroundStyle(.tint)
                    .frame(width: 40)
                VStack(alignment: .leading, spacing: 4) {
                    configuration.title?.font(.headline)
                    configuration.message?.font(.subheadline).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button {
                    configuration.tip.invalidate(reason: .tipClosed)
                    FeatureTips.closed(configuration.tip.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(.quaternary, in: Circle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help("Close")
                .accessibilityLabel("Close tip")
            }
            ForEach(configuration.actions) { action in
                Button(action: action.handler) {
                    action.label().frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .focusable(false)
            }
        }
        .padding(16)
        .frame(width: 400)
    }
}
