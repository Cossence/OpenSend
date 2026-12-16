import AppKit
import SwiftUI

/// The moment a phone connects: the files rise into place, a small badge
/// names the phone, and a soft system sound plays (can be turned off).
struct ConnectedBanner: View {
    let name: String
    @State private var shown = false

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(Color.green.gradient).frame(width: 26, height: 26)
                Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                    .scaleEffect(shown ? 1 : 0.2)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text("Connected").font(.system(size: 13, weight: .semibold))
                Text(name).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 9)
        .padding(.leading, 10)
        .padding(.trailing, 16)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.08)))
        .shadow(color: .black.opacity(0.25), radius: 12, y: 6)
        .scaleEffect(shown ? 1 : 0.85)
        .opacity(shown ? 1 : 0)
        .offset(y: shown ? 0 : -12)
        .onAppear {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.75)) { shown = true }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(name) connected")
    }
}

enum ConnectSound {
    static let key = "playConnectSound"
    static var isOn: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    /// macOS's own soft "Glass" chime, quietly.
    @MainActor static func play() {
        guard isOn, let sound = NSSound(named: "Glass") else { return }
        sound.volume = 0.35
        sound.play()
    }
}
