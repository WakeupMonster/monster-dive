import AppKit
import SwiftUI

enum Brand {
    static let orange = Color(red: 1, green: 0.384, blue: 0.141)       // #FF6224
    static let ink = Color(red: 0.169, green: 0.102, blue: 0.078)      // #2B1A14
    static let cream = Color(red: 1, green: 0.992, blue: 0.941)        // #FFFDF0
}

/// The floating pill at the top of the screen, styled like a small CRT
/// screen: near-black glass, faint scanlines, orange phosphor. It never
/// takes focus.
struct PillView: View {
    @ObservedObject var c: Controller

    var title: String {
        if let p = c.problem { return p }
        switch c.phase {
        case .off: return Controller.keepListening ? "Press \(AppDelegate.hotKeyLabel) once, then just talk" : "Hold \(AppDelegate.hotKeyLabel) to talk"
        case .connecting: return "Waking up…"
        case .listening:
            if !c.heard.isEmpty { return c.heard }
            if c.mode == .handsFree { return "Listening… just talk" }
            return c.micOpen ? (Controller.keepListening ? "Listening…" : "Listening… let go to send") : "Hold \(AppDelegate.hotKeyLabel) to talk"
        case .working: return c.action.isEmpty ? "Working…" : c.action
        case .speaking: return c.said.isEmpty ? "…" : c.said
        case .error: return c.problem ?? "Something went wrong"
        }
    }

    var subtitle: String? {
        switch c.phase {
        case .off: return Controller.keepListening ? "Say “bas” or tap again to stop" : "Tap for hands-free · say “bas” to stop"
        case .listening where c.mode == .handsFree && c.heard.isEmpty: return "Hands-free · say “bas” or tap \(AppDelegate.hotKeyLabel) to stop"
        case .working, .speaking: return c.heard.isEmpty ? nil : "“\(c.heard)”"
        default: return nil
        }
    }

    @State private var hover = false

    var mood: BitView.Mood {
        if c.phase == .error { return .error }
        if c.justDone { return .done }
        switch c.phase {
        case .off: return .idle
        case .connecting: return .thinking
        case .listening: return (c.micOpen || c.mode == .handsFree) ? .listening : .idle
        case .working: return (c.action.isEmpty || c.action.hasPrefix("Thinking")) ? .thinking : .working
        case .speaking: return .speaking
        case .error: return .error
        }
    }

    /// What Bit says in its bubble, or nil for no bubble.
    var bubble: String? {
        if c.phase == .error { return title }
        if c.justDone, !c.said.isEmpty { return c.said }
        if !c.on { return hover ? (Controller.keepListening ? "Press \(AppDelegate.hotKeyLabel) once, then just talk · drag me anywhere" : "Hold \(AppDelegate.hotKeyLabel) to talk · drag me anywhere") : nil }
        return title
    }

    @AppStorage(Controller.skinKey) private var skinName = "bit"

    @ViewBuilder var character: some View {
        let skin = Skin(rawValue: skinName) ?? .bit
        if skin == .bit {
            BitView(mood: mood, level: c.level, scale: 1.1)
        } else if let art = ImageSkin.load(skin) {
            ImageSkinView(art: art, skin: skin, mood: mood, level: c.level, height: 74)
        } else {
            SkinView(skin: skin, mood: mood, level: c.level, cell: 3.2)
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Color.clear.frame(width: 300 - 26 - 8)
            character
                .padding(.top, 5)
                .offset(y: mood == .done ? -3 : 0)
                .animation(.spring(response: 0.25, dampingFraction: 0.45), value: mood == .done)
                .contentShape(Rectangle())
                .onTapGesture { c.toggle() }
                .gesture(DragGesture(minimumDistance: 4)
                    .onChanged { _ in AppDelegate.shared?.dragPanel(done: false) }
                    .onEnded { _ in AppDelegate.shared?.dragPanel(done: true) })
                .onHover { hover = $0 }
            if let text = bubble {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(text)
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(c.phase == .error ? Color(red: 0.8, green: 0.15, blue: 0.1) : BitView.ink)
                            .lineLimit(2)
                        if let s = subtitle, c.on, !c.justDone {
                            Text(s).font(.system(size: 11, weight: .medium, design: .rounded))
                                .foregroundStyle(BitView.ink.opacity(0.55)).lineLimit(1)
                        }
                    }
                    if c.on {
                        Button { c.stop() } label: {
                            ZStack {
                                Circle().fill(BitView.ink.opacity(0.08))
                                Rectangle().fill(BitView.ink).frame(width: 7, height: 7)
                            }.frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain)
                        .help("Stop")
                    }
                }
                .padding(.horizontal, 11).padding(.vertical, 7)
                .background(BubbleShape().fill(Color.white.opacity(0.97)))
                .overlay(BubbleShape().stroke(BitView.ink.opacity(0.12), lineWidth: 1))
                .frame(maxWidth: 270, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
                .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .leading)))
            }
            Spacer(minLength: 0)
        }
        .frame(width: 600, height: 90, alignment: .topLeading)
        .animation(.easeOut(duration: 0.18), value: bubble)
    }

    @ViewBuilder var lead: some View {
        switch c.phase {
        case .listening, .speaking:
            PixelBars(level: c.phase == .listening ? c.level : 0.55, live: c.phase == .speaking || c.micOpen || c.mode == .handsFree)
        case .connecting, .working:
            BlinkBlock()
        case .error:
            Text("!").font(.system(size: 20, weight: .heavy, design: .monospaced)).foregroundStyle(Color(red: 1, green: 0.4, blue: 0.35))
        case .off:
            PixelArrowView(cell: 1.6).shadow(color: Brand.orange.opacity(0.6), radius: 3)
        }
    }
}

/// Speech bubble with a small tail pointing left, at Bit.
struct BubbleShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path(roundedRect: r, cornerRadius: 12)
        let y = min(r.minY + 18, r.midY)
        p.move(to: CGPoint(x: r.minX + 1, y: y - 5))
        p.addLine(to: CGPoint(x: r.minX - 6, y: y))
        p.addLine(to: CGPoint(x: r.minX + 1, y: y + 5))
        p.closeSubpath()
        return p
    }
}

/// Flush against the top of the screen like a notch: square top, round
/// bottom corners. No shadow, no blur.
struct NotchShape: Shape {
    var radius: CGFloat
    var animatableData: CGFloat { get { radius } set { radius = newValue } }
    func path(in r: CGRect) -> Path {
        var p = Path()
        let rr = min(radius, r.height / 2, r.width / 2)
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - rr))
        p.addQuadCurve(to: CGPoint(x: r.maxX - rr, y: r.maxY), control: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + rr, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.minX, y: r.maxY - rr), control: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

/// Very faint horizontal lines, like a CRT screen.
struct Scanlines: View {
    var body: some View {
        Canvas { ctx, size in
            var y: CGFloat = 0
            while y < size.height {
                ctx.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(.white.opacity(0.035)))
                y += 3
            }
        }
        .allowsHitTesting(false)
    }
}

/// Five orange "phosphor" bars that move in pixel steps with the voice.
struct PixelBars: View {
    var level: Float
    var live: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 15, paused: !live)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 2.5) {
                ForEach(0..<5, id: \.self) { i in
                    let wobble = (sin(t * 7 + Double(i) * 1.3) + 1) / 2
                    let v = live ? max(0.18, min(1, Double(level) * 2.2 * (0.55 + 0.45 * wobble) + 0.12 * wobble)) : 0.2
                    let steps = (v * 6).rounded() / 6
                    Rectangle().fill(Brand.orange)
                        .frame(width: 3.5, height: max(4, 26 * steps))
                        .shadow(color: Brand.orange.opacity(0.8), radius: 3)
                }
            }
        }
    }
}

/// A blinking block cursor while it connects or thinks.
struct BlinkBlock: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { tl in
            let on = Int(tl.date.timeIntervalSinceReferenceDate * 2) % 2 == 0
            Rectangle().fill(Brand.orange.opacity(on ? 1 : 0.15))
                .frame(width: 10, height: 18)
                .shadow(color: Brand.orange.opacity(on ? 0.8 : 0), radius: 4)
        }
    }
}

struct OrangeButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold, design: .rounded))
            .foregroundStyle(Color(red: 0.09, green: 0.07, blue: 0.05))
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(Brand.orange.opacity(configuration.isPressed ? 0.75 : 1)))
    }
}

import AVFoundation
