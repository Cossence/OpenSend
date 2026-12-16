import AppKit
import SwiftUI

/// The launch animation, over the app's own window (toolbar and sidebar too) and
/// resizing with it: the icon's ring draws itself and the arrow launches through
/// its opening. A click skips it; Reduce Motion turns it off.
@MainActor
enum LaunchSplash {
    private static var shown = false
    private static var view: NSView?

    static func show() {
        guard !shown, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        shown = true
        Task {
            // The window exists a moment after the first view appears. Its frame
            // view, unlike the content view, also covers the title bar.
            var frame: NSView?
            for _ in 0..<50 where frame == nil {
                frame = NSApp.windows.first { $0.isVisible && $0.styleMask.contains(.titled) }?.contentView?.superview
                if frame == nil { try? await Task.sleep(for: .milliseconds(20)) }
            }
            guard let frame else { return }
            let start = Date()
            let splash = NSHostingView(rootView:
                TimelineView(.animation) { context in
                    LaunchFrame(time: context.date.timeIntervalSince(start))
                }
                .onTapGesture { dismiss() }
                .accessibilityHidden(true))
            splash.sizingOptions = [] // take the window's size, never set it
            splash.frame = frame.bounds
            splash.autoresizingMask = [.width, .height]
            frame.addSubview(splash)
            view = splash
            try? await Task.sleep(for: .seconds(LaunchFrame.duration))
            dismiss()
        }
    }

    private static func dismiss() {
        view?.removeFromSuperview()
        view = nil
    }
}

/// One moment of the sequence, sized from whatever space it is given.
struct LaunchFrame: View {
    static let duration = 2.8
    let time: Double

    private static let green = Color(red: 0x3D / 255.0, green: 0xDC / 255.0, blue: 0x84 / 255.0)
    private static let blue = Color(red: 0x2F / 255.0, green: 0x86 / 255.0, blue: 1)

    /// How far through the stretch from `a` to `b` seconds, 0…1.
    private func phase(_ a: Double, _ b: Double) -> Double { min(1, max(0, (time - a) / (b - a))) }
    private func easeOut(_ x: Double) -> Double { 1 - pow(1 - x, 3) }
    private func overshoot(_ x: Double) -> Double { 1 + 2.7 * pow(x - 1, 3) + 1.7 * pow(x - 1, 2) }

    var body: some View {
        Canvas { context, size in
            let centre = CGPoint(x: size.width / 2, y: size.height * 0.46)
            // The icon's 1024 grid, scaled so the ring suits any screen.
            let unit = min(size.width, size.height) * 0.30 / 536
            func point(_ x: Double, _ y: Double) -> CGPoint {
                CGPoint(x: centre.x + (x - 512) * unit, y: centre.y + (y - 512) * unit)
            }
            let radius = 220 * unit
            let fade = 1 - phase(2.35, Self.duration)
            context.opacity = fade
            context.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .color(Color(red: 0.04, green: 0.04, blue: 0.055)))

            // The ring draws itself.
            let drawn = easeOut(phase(0.15, 1.05))
            if drawn > 0 {
                var ring = Path()
                ring.addArc(center: centre, radius: radius, startAngle: .degrees(-90),
                            endAngle: .degrees(-90 - 270 * drawn), clockwise: true)
                context.stroke(ring, with: .color(.white), style: StrokeStyle(lineWidth: 96 * unit, lineCap: .round))
            }

            // The arrow pops into the gap, pulls back, then shoots off the screen.
            let pop = phase(0.8, 1.25)
            if pop > 0 {
                let pull = sin(phase(1.55, 1.85) * .pi / 2) * -46
                let launch = pow(phase(1.85, 2.45), 2) * hypot(size.width, size.height) / unit
                let travel = pull * (1 - phase(1.85, 2.0)) + launch // along the diagonal, up and right
                let scale = max(0, overshoot(pop))
                func arrow(_ x: Double, _ y: Double) -> CGPoint {
                    point(650 + (x - 650) * scale + travel * 0.707, 374 + (y - 374) * scale - travel * 0.707)
                }
                for (corners, colour) in [([(729.0, 295.0), (548.0, 359.0), (621.0, 403.0)], Self.green),
                                          ([(729.0, 295.0), (621.0, 403.0), (665.0, 476.0)], Self.blue)] {
                    var wing = Path()
                    wing.addLines(corners.map { arrow($0.0, $0.1) })
                    wing.closeSubpath()
                    context.fill(wing, with: .color(colour))
                    context.stroke(wing, with: .color(colour), style: StrokeStyle(lineWidth: 12 * unit, lineJoin: .round))
                }
            }

            // The name rises into place under the mark.
            let named = easeOut(phase(1.0, 1.6))
            if named > 0 {
                context.opacity = fade * named
                context.draw(Text("OpenSend").font(.system(size: radius * 0.42, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white),
                             at: CGPoint(x: centre.x, y: centre.y + radius * 1.85 + (1 - named) * radius * 0.25))
            }
        }
        .contentShape(Rectangle())
        .ignoresSafeArea()
    }
}
