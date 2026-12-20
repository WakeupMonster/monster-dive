import AppKit
import SwiftUI

/// Dive's own cursor: an orange pixel arrow that jumps to whatever Dive
/// clicks, with a short pixel trail and a square click ripple. It is only a
/// picture over the screen (clicks pass through); the action itself is never
/// delayed by it, and the person's own pointer is left where it was.
@MainActor
final class CursorOverlay: ObservableObject {
    static let shared = CursorOverlay()

    struct Mark: Identifiable { let id = UUID(); var p: CGPoint; var born: Date }

    @Published var pos: CGPoint?
    @Published var trail: [Mark] = []
    @Published var ripples: [Mark] = []
    @Published var label = ""
    /// Where flights start: Bit's screen (global top-left points).
    var home: CGPoint?
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?
    private var flight = 0

    /// Global top-left points of the main display → this panel's view points.
    private var origin: CGPoint { CGDisplayBounds(CGMainDisplayID()).origin }

    func install() {
        guard panel == nil, let screen = NSScreen.screens.first else { return }
        let p = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.contentView = NSHostingView(rootView: OverlayView(m: self))
        p.setFrame(screen.frame, display: false)
        p.orderFrontRegardless()
        panel = p
    }

    /// Fly to a global point (top-left origin) and ripple there.
    func fly(to target: CGPoint, label: String = "") {
        install()
        hideWork?.cancel()
        flight += 1
        let id = flight
        let t = CGPoint(x: target.x - origin.x, y: target.y - origin.y)
        self.label = label
        // Start from the last spot, or a little up and to the left.
        let start = pos ?? home.map { CGPoint(x: $0.x - origin.x, y: $0.y - origin.y) } ?? CGPoint(x: t.x - 160, y: t.y - 110)
        let steps = 10
        let lift = min(90, hypot(t.x - start.x, t.y - start.y) * 0.25)
        for i in 1...steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(28 * i)) { [weak self] in
                guard let self, self.flight == id else { return }
                let k = Double(i) / Double(steps), e = 1 - pow(1 - k, 3)
                if let p = self.pos { self.trail.append(Mark(p: p, born: Date())) }
                let x = start.x + (t.x - start.x) * e
                let y = start.y + (t.y - start.y) * e - sin(k * .pi) * lift
                // Snap to a 3-point grid: it moves like a pixel cursor.
                self.pos = CGPoint(x: (x / 3).rounded() * 3, y: (y / 3).rounded() * 3)
                if i == steps {
                    self.pos = t
                    for d in [0, 110, 220] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(d)) {
                            self.ripples.append(Mark(p: t, born: Date()))
                        }
                    }
                }
            }
        }
        let hide = DispatchWorkItem { [weak self] in
            guard let self, self.flight == id else { return }
            self.pos = nil; self.trail = []; self.ripples = []; self.label = ""
        }
        hideWork = hide
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4, execute: hide)
    }

    func prune() {
        let now = Date()
        trail.removeAll { now.timeIntervalSince($0.born) > 0.28 }
        ripples.removeAll { now.timeIntervalSince($0.born) > 0.6 }
    }
}

struct OverlayView: View {
    @ObservedObject var m: CursorOverlay

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60)) { tl in
            let now = tl.date
            ZStack(alignment: .topLeading) {
                Color.clear
                ForEach(m.trail) { t in
                    let age = now.timeIntervalSince(t.born) / 0.28
                    Rectangle().fill(Brand.orange.opacity(max(0, 0.55 * (1 - age))))
                        .frame(width: 6, height: 6)
                        .position(x: t.p.x + 3, y: t.p.y + 3)
                }
                ForEach(m.ripples) { r in
                    let age = min(1, now.timeIntervalSince(r.born) / 0.55)
                    // Stepped growth: the ripple is square and pixelated.
                    let size = 10 + (age * 6).rounded(.down) * 11
                    Rectangle().stroke(Brand.orange, lineWidth: 3)
                        .frame(width: size, height: size)
                        .opacity(1 - age)
                        .position(r.p)
                }
                if let p = m.pos {
                    PixelArrowView(cell: 2.4)
                        .shadow(color: Brand.orange.opacity(0.7), radius: 4)
                        .position(x: p.x + 13, y: p.y + 20)
                    if !m.label.isEmpty {
                        Text(m.label)
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Capsule().fill(Color.black.opacity(0.82)))
                            .fixedSize()
                            .position(x: p.x + 34 + CGFloat(m.label.count) * 3.3, y: p.y + 48)
                    }
                }
            }
            .onChange(of: tl.date) { _, _ in m.prune() }
        }
        .allowsHitTesting(false)
    }
}
