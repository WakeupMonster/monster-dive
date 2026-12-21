import AppKit
import SwiftUI

/// Dive draws on the screen to show things: a pen circle round a button, a
/// highlighter over a line of text, an arrow with a note, numbered steps,
/// or a spotlight that dims everything else. Like a teacher's marker on a
/// glass over the screen: clicks pass straight through, and the marks fade
/// on their own (or when the user says "hata do").
@MainActor
final class Annotations: ObservableObject {
    static let shared = Annotations()

    enum Kind: String, CaseIterable { case circle, highlight, underline, box, arrow, note, step, spotlight, point }

    struct Mark: Identifiable {
        let id = UUID()
        var kind: Kind
        var rect: CGRect          // the target, in this panel's points (top-left origin)
        var text: String
        var color: Color
        var number: Int
        var born: Date
        var seed: Double
    }

    @Published var marks: [Mark] = []
    @Published var caption = ""
    @Published var fadeAt: Date?
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?

    private var origin: CGPoint { CGDisplayBounds(CGMainDisplayID()).origin }

    func install() {
        guard panel == nil, let screen = NSScreen.screens.first else { return }
        let p = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.contentView = NSHostingView(rootView: AnnotationView(m: self))
        p.setFrame(screen.frame, display: false)
        p.orderFrontRegardless()
        panel = p
    }

    /// Shows marks for `seconds` (0 = until cleared). Global top-left rects.
    func show(_ items: [(Kind, CGRect, String, Color)], caption: String, seconds: Double, add: Bool) {
        install()
        hideWork?.cancel()
        if !add { marks = [] }
        let now = Date()
        var step = marks.filter { $0.kind == .step }.count
        for (i, it) in items.enumerated() {
            if it.0 == .step { step += 1 }
            let r = it.1.offsetBy(dx: -origin.x, dy: -origin.y)
            // one after the other, like a hand drawing them
            marks.append(Mark(kind: it.0, rect: r, text: it.2, color: it.3, number: step,
                              born: now.addingTimeInterval(Double(i) * 0.35), seed: Double.random(in: 0...1000)))
        }
        self.caption = caption
        panel?.orderFrontRegardless()
        if seconds > 0 {
            fadeAt = now.addingTimeInterval(seconds)
            let w = DispatchWorkItem { [weak self] in self?.clear() }
            hideWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 0.5, execute: w)
        } else { fadeAt = nil }
    }

    func clear() {
        hideWork?.cancel()
        marks = []; caption = ""; fadeAt = nil
    }

    // MARK: Finding what to mark

    /// A target by "#n" from the last look, by the name of a button/link/
    /// field, or by any text that is visible on screen (read from the
    /// pixels, so text inside images, PDFs and videos works too).
    nonisolated static func locate(_ target: String) async -> CGRect? {
        let t = target.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return nil }
        if t.hasPrefix("#"), let i = Int(t.dropFirst()) {
            return await MainActorHop.run { i >= 0 && i < AX.lastItems.count ? AX.lastItems[i].frame : nil }
        }
        let want = AX.norm(t)
        // Exact or near-exact names in the accessibility tree first (fast).
        let ax = await MainActorHop.run { () -> CGRect? in
            let items = AX.items(limit: 400, budget: 0.7).filter { $0.frame.width > 2 && $0.frame.height > 2 }
            if let it = items.first(where: { AX.norm($0.label) == want }) { return it.frame }
            if want.count >= 4, let it = items.filter({ AX.norm($0.label).contains(want) }).min(by: { $0.label.count < $1.label.count }) { return it.frame }
            return nil
        }
        if let ax { return ax }
        // Then the words drawn on screen.
        let lines = await ScreenText.lines()
        let low = t.lowercased()
        let hits = lines.filter { $0.0.lowercased().contains(low) }.sorted { $0.0.count < $1.0.count }
        if let (text, r) = hits.first {
            // Narrow the line's box to the words asked for.
            let s = text.lowercased()
            if let range = s.range(of: low), s.count > low.count + 2 {
                let a = Double(s.distance(from: s.startIndex, to: range.lowerBound)) / Double(s.count)
                let b = Double(low.count) / Double(s.count)
                return CGRect(x: r.minX + r.width * a, y: r.minY, width: max(20, r.width * b), height: r.height)
            }
            return r
        }
        // Words of the target, in any line.
        let words = low.split(separator: " ").filter { $0.count > 2 }
        if !words.isEmpty, let best = lines.max(by: { a, b in
            words.filter { a.0.lowercased().contains($0) }.count < words.filter { b.0.lowercased().contains($0) }.count
        }), words.filter({ best.0.lowercased().contains($0) }).count * 2 >= words.count {
            return best.1
        }
        return nil
    }

    nonisolated static func color(_ name: String, for kind: Kind) -> Color {
        switch name.lowercased() {
        case "yellow": return Color(red: 1, green: 0.86, blue: 0.1)
        case "green": return Color(red: 0.2, green: 0.85, blue: 0.4)
        case "blue": return Color(red: 0.2, green: 0.55, blue: 1)
        case "red": return Color(red: 1, green: 0.22, blue: 0.25)
        case "pink": return Color(red: 1, green: 0.3, blue: 0.7)
        case "orange": return Brand.orange
        default: return kind == .highlight ? Color(red: 1, green: 0.86, blue: 0.1) : Brand.orange
        }
    }
}

// MARK: - Drawing

/// A hand-drawn loop round a rect: a little wobble, and the pen goes a bit
/// past where it started, the way a real marker circle looks.
func penLoop(_ r: CGRect, seed: Double, progress: Double) -> Path {
    var p = Path()
    let c = CGPoint(x: r.midX, y: r.midY)
    let rx = r.width / 2 + max(10, r.height * 0.35), ry = r.height / 2 + max(8, r.height * 0.3)
    let start = -2.2 + sin(seed) * 0.4
    let total = 2 * Double.pi * 1.1
    let n = 90
    let end = Int(Double(n) * max(0, min(1, progress)))
    guard end > 1 else { return p }
    for i in 0...end {
        let k = Double(i) / Double(n)
        let a = start + total * k
        let wob = 1 + 0.045 * sin(a * 3 + seed) + 0.03 * k
        let pt = CGPoint(x: c.x + cos(a) * rx * wob, y: c.y + sin(a) * ry * wob)
        if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
    }
    return p
}

/// A slightly wavy pen line under a rect.
func penUnderline(_ r: CGRect, seed: Double, progress: Double) -> Path {
    var p = Path()
    let y = r.maxY + 4
    let n = 40, end = Int(Double(n) * max(0, min(1, progress)))
    guard end > 1 else { return p }
    for i in 0...end {
        let k = Double(i) / Double(n)
        let pt = CGPoint(x: r.minX - 4 + (r.width + 8) * k, y: y + sin(k * 9 + seed) * 1.8 + k * 2)
        if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
    }
    return p
}

/// A curved arrow from `from` to just outside the target, with a head.
func penArrow(from a: CGPoint, to r: CGRect, progress: Double) -> (Path, Path) {
    let c = CGPoint(x: r.midX, y: r.midY)
    let dx = c.x - a.x, dy = c.y - a.y, len = max(1, hypot(dx, dy))
    let pad = min(r.width, r.height) / 2 + 10
    let tip = CGPoint(x: c.x - dx / len * pad, y: c.y - dy / len * pad)
    let ctrl = CGPoint(x: (a.x + tip.x) / 2 - dy / len * 40, y: (a.y + tip.y) / 2 + dx / len * 40)
    var line = Path()
    let n = 30, end = Int(Double(n) * max(0, min(1, progress)))
    var last = a
    if end > 1 {
        for i in 0...end {
            let t = Double(i) / Double(n)
            let x = (1 - t) * (1 - t) * a.x + 2 * (1 - t) * t * ctrl.x + t * t * tip.x
            let y = (1 - t) * (1 - t) * a.y + 2 * (1 - t) * t * ctrl.y + t * t * tip.y
            if i == 0 { line.move(to: a) } else { line.addLine(to: CGPoint(x: x, y: y)) }
            last = CGPoint(x: x, y: y)
        }
    }
    var head = Path()
    if progress >= 1 {
        let ang = atan2(tip.y - ctrl.y, tip.x - ctrl.x)
        for s in [-0.55, 0.55] {
            head.move(to: tip)
            head.addLine(to: CGPoint(x: tip.x - cos(ang + s) * 16, y: tip.y - sin(ang + s) * 16))
        }
    }
    _ = last
    return (line, head)
}

/// Where an arrow or a note starts: in the open space beside the target.
func notePoint(for r: CGRect, in size: CGSize) -> CGPoint {
    let right = r.maxX + 190 < size.width
    let up = r.minY > 160
    return CGPoint(x: right ? r.maxX + 120 : max(110, r.minX - 120), y: up ? r.minY - 90 : r.maxY + 90)
}

struct AnnotationView: View {
    @ObservedObject var m: Annotations

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60)) { tl in
            GeometryReader { geo in
                let now = tl.date
                let fade = m.fadeAt.map { max(0, min(1, $0.timeIntervalSince(now) / 0.5)) } ?? 1
                ZStack(alignment: .topLeading) {
                    Color.clear
                    spotlight(now: now, size: geo.size)
                    ForEach(m.marks) { mk in
                        MarkView(mk: mk, now: now, size: geo.size)
                    }
                    if !m.caption.isEmpty {
                        CaptionView(text: m.caption)
                            .position(x: geo.size.width / 2, y: geo.size.height - 90)
                    }
                }
                .opacity(fade)
            }
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder func spotlight(now: Date, size: CGSize) -> some View {
        let spots = m.marks.filter { $0.kind == .spotlight }
        if !spots.isEmpty {
            let k = min(1, max(0, now.timeIntervalSince(spots[0].born) / 0.35))
            Canvas { ctx, sz in
                var p = Path(CGRect(origin: .zero, size: sz))
                for s in spots { p.addPath(Path(roundedRect: s.rect.insetBy(dx: -14, dy: -12), cornerRadius: 12)) }
                ctx.fill(p, with: .color(.black.opacity(0.5 * k)), style: FillStyle(eoFill: true))
                for s in spots {
                    ctx.stroke(Path(roundedRect: s.rect.insetBy(dx: -14, dy: -12), cornerRadius: 12),
                               with: .color(s.color.opacity(k)), lineWidth: 3)
                }
            }
        }
    }
}

struct MarkView: View {
    let mk: Annotations.Mark
    let now: Date
    let size: CGSize

    var body: some View {
        let t = now.timeIntervalSince(mk.born)
        let k = max(0, min(1, t / 0.45))
        let e = 1 - pow(1 - k, 3)
        ZStack(alignment: .topLeading) {
            if t >= 0 { drawing(e) }
        }
    }

    var pen: StrokeStyle { StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round) }

    @ViewBuilder func drawing(_ e: Double) -> some View {
        let r = mk.rect
        switch mk.kind {
        case .circle:
            penLoop(r, seed: mk.seed, progress: e).stroke(mk.color, style: pen)
                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
            label(at: CGPoint(x: r.midX, y: r.minY - max(26, r.height * 0.4 + 20)), e)
        case .highlight:
            // A marker stroke: see-through yellow with a brighter edge, so it
            // reads on white pages and on dark ones.
            RoundedRectangle(cornerRadius: 3).fill(mk.color.opacity(0.4))
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(mk.color.opacity(0.85), lineWidth: 1.5))
                .frame(width: (r.width + 10) * e, height: r.height + 6)
                .rotationEffect(.degrees(-0.6))
                .position(x: r.minX - 5 + (r.width + 10) * e / 2, y: r.midY)
            label(at: CGPoint(x: r.midX, y: r.minY - 22), e)
        case .underline:
            penUnderline(r, seed: mk.seed, progress: e).stroke(mk.color, style: pen)
            label(at: CGPoint(x: r.midX, y: r.maxY + 28), e)
        case .box:
            RoundedRectangle(cornerRadius: 8)
                .trim(from: 0, to: e)
                .stroke(mk.color, style: pen)
                .frame(width: r.width + 16, height: r.height + 12)
                .position(x: r.midX, y: r.midY)
                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
            label(at: CGPoint(x: r.midX, y: r.minY - 24), e)
        case .arrow, .note:
            let a = notePoint(for: r, in: size)
            if mk.kind == .arrow {
                let (line, head) = penArrow(from: a, to: r, progress: e)
                line.stroke(mk.color, style: pen).shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                head.stroke(mk.color, style: pen)
            }
            if !mk.text.isEmpty {
                NoteCard(text: mk.text, color: mk.color)
                    .position(a)
                    .opacity(e)
                    .scaleEffect(0.9 + 0.1 * e)
            }
        case .step:
            ZStack {
                Circle().fill(mk.color)
                Text("\(mk.number)").font(.system(size: 16, weight: .heavy, design: .rounded)).foregroundStyle(.white)
            }
            .frame(width: 30, height: 30)
            .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
            .scaleEffect(e)
            .position(x: r.minX - 6, y: r.minY - 6)
            RoundedRectangle(cornerRadius: 8).stroke(mk.color.opacity(0.9), style: StrokeStyle(lineWidth: 3, dash: [7, 5]))
                .frame(width: r.width + 12, height: r.height + 10).position(x: r.midX, y: r.midY).opacity(e)
            if !mk.text.isEmpty {
                NoteCard(text: mk.text, color: mk.color, small: true)
                    .fixedSize()
                    .position(x: r.minX + 30 + CGFloat(min(mk.text.count, 34)) * 3.6, y: r.maxY + 26)
                    .opacity(e)
            }
        case .point:
            PixelArrowView(cell: 2.6)
                .shadow(color: mk.color.opacity(0.8), radius: 5)
                .position(x: r.midX + 14, y: r.midY + 22 - 6 * sin(now.timeIntervalSince(mk.born) * 5))
            label(at: CGPoint(x: r.midX + 40, y: r.midY + 64), e)
        case .spotlight:
            label(at: CGPoint(x: r.midX, y: r.maxY + 34), e)
        }
    }

    @ViewBuilder func label(at p: CGPoint, _ e: Double) -> some View {
        if !mk.text.isEmpty {
            Text(mk.text)
                .font(.custom("Marker Felt", size: 21).weight(.bold))
                .foregroundStyle(mk.kind == .highlight ? Color(red: 0.95, green: 0.6, blue: 0) : mk.color)
                .shadow(color: .black.opacity(0.8), radius: 0, x: 1, y: 1)
                .shadow(color: .white.opacity(0.9), radius: 3)
                .fixedSize()
                .position(x: min(max(p.x, 120), size.width - 120), y: max(24, p.y))
                .opacity(e)
        }
    }
}

struct NoteCard: View {
    let text: String
    let color: Color
    var small = false

    var body: some View {
        Text(text)
            .font(.system(size: small ? 13 : 15, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: small ? 260 : 300, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.86)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(color, lineWidth: 2))
            .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
    }
}

struct CaptionView: View {
    let text: String
    var body: some View {
        HStack(spacing: 10) {
            PixelArrowView(cell: 1.6)
            Text(text)
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 720)
        .padding(.horizontal, 18).padding(.vertical, 12)
        .background(Capsule().fill(Color.black.opacity(0.85)))
        .overlay(Capsule().stroke(Brand.orange.opacity(0.8), lineWidth: 1.5))
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }
}
