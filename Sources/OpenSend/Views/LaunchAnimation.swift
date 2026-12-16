import SwiftUI

/// The app icon coming to life as the app starts: the ring draws itself, the
/// arrow leaves through its opening, and the whole thing fades to the window.
/// It never blocks clicks, and is skipped with Reduce Motion.
struct LaunchAnimation: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drawn = false
    @State private var sent = false
    @State private var finished = false

    var body: some View {
        if !finished && !reduceMotion {
            ZStack {
                Color(nsColor: .windowBackgroundColor)
                LaunchMark(drawn: drawn, sent: sent)
                    .frame(width: 180, height: 180)
            }
            .ignoresSafeArea()
            .transition(.opacity)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task {
                withAnimation(.easeInOut(duration: 0.55)) { drawn = true }
                try? await Task.sleep(for: .milliseconds(350))
                withAnimation(.spring(duration: 0.45, bounce: 0.35)) { sent = true }
                try? await Task.sleep(for: .milliseconds(700))
                withAnimation(.easeOut(duration: 0.3)) { finished = true }
            }
        }
    }
}

/// The icon's shapes, in the 1024-point grid it was drawn on.
struct LaunchMark: View {
    var drawn: Bool
    var sent: Bool

    var body: some View {
        GeometryReader { geo in
            let unit = geo.size.width / 824 // the icon's tile, without its margin
            ZStack {
                RoundedRectangle(cornerRadius: 186, style: .continuous)
                    .fill(Color(red: 0x11 / 255.0, green: 0x11 / 255.0, blue: 0x13 / 255.0))
                    .frame(width: 824, height: 824)
                    .position(x: 512, y: 512)
                // From the top, anticlockwise round to the right.
                Path { $0.addArc(center: CGPoint(x: 512, y: 512), radius: 220,
                                 startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: true) }
                    .trim(from: 0, to: drawn ? 1 : 0)
                    .stroke(.white, style: StrokeStyle(lineWidth: 96, lineCap: .round))
                Group {
                    wing([(783, 241), (548, 359), (621, 403)], Color(red: 0x3D / 255.0, green: 0xDC / 255.0, blue: 0x84 / 255.0))
                    wing([(783, 241), (621, 403), (665, 476)], Color(red: 0x2F / 255.0, green: 0x86 / 255.0, blue: 1))
                }
                .offset(x: sent ? 0 : -150, y: sent ? 0 : 150)
                .scaleEffect(sent ? 1 : 0.4)
                .opacity(sent ? 1 : 0)
            }
            .frame(width: 1024, height: 1024)
            .scaleEffect(unit)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
    }

    private func wing(_ points: [(CGFloat, CGFloat)], _ color: Color) -> some View {
        let path = Path { path in
            path.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
            path.closeSubpath()
        }
        return ZStack {
            path.fill(color)
            path.stroke(color, style: StrokeStyle(lineWidth: 12, lineJoin: .round))
        }
    }
}
