import AppKit

/// Jumps inside the video on screen ("15 minute aage badha do").
enum Seek {
    /// The player's time bar. Players hide it until the mouse moves over
    /// the video, so move there first.
    static func bar() async -> (item: AX.Item, now: Double, end: Double)? {
        for round in 0..<3 {
            await MainActorHop.run {
                if let c = Input.frontWindowCenter() {
                    // over the player: a little above the middle, left of any side list
                    WhatsApp.hover(CGPoint(x: c.x - 120 + CGFloat(round * 14), y: c.y - 60))
                }
            }
            try? await Task.sleep(nanoseconds: 350_000_000)
            let items = await MainActorHop.run { AX.items(limit: 1500, budget: 1.2, cap: 1500) }
            var found: [(item: AX.Item, now: Double, end: Double)] = []
            for it in items where it.inPage && it.role == "AXSlider" && !AX.norm(it.label).contains("volume") && it.frame.width > 200 {
                func num(_ k: String) -> Double? {
                    let v = AX.attr(it.element, k)
                    return (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init)
                }
                if let now = num(kAXValueAttribute), let end = num(kAXMaxValueAttribute), end > 1 { found.append((it, now, end)) }
            }
            // Pages can hold several bars: the player's own says "seek".
            let best = found.first { AX.norm($0.item.label).contains("seek") } ?? found.max { $0.item.frame.width < $1.item.frame.width }
            let ad = items.contains { $0.inPage && ["skip ad", "skip ads", "sponsored", "visit advertiser"].contains(where: AX.norm($0.label).hasPrefix) }
            Trace.log("seek_bars", ["bars": found.map { "\($0.item.label.prefix(60)) \($0.now)/\($0.end) w\(Int($0.item.frame.width))" }, "ad": ad])
            if let best {
                // Prime Video's bar runs from 0 to 100, not in seconds.
                if best.end == 100, let t = await percent(best.item, best.now, items) { return (best.item, t.now, t.end) }
                return best
            }
        }
        return nil
    }

    /// The real length behind a 0 to 100 bar: from the times on the player,
    /// else by moving a little with the arrow key and seeing how far it went.
    nonisolated(unsafe) static var learned: (title: String, end: Double)?
    static func percent(_ bar: AX.Item, _ now: Double, _ items: [AX.Item]) async -> (now: Double, end: Double)? {
        func secs(_ s: String) -> [Double] {
            guard let re = try? NSRegularExpression(pattern: #"(?<![\d:])(?:(\d{1,2}):)?(\d{1,2}):(\d{2})(?![\d:])"#) else { return [] }
            return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { m in
                (1...3).map { Range(m.range(at: $0), in: s).flatMap { Double(s[$0]) } ?? 0 }.reduce(0) { $0 * 60 + $1 }
            }
        }
        let title = await MainActorHop.run { AX.frontWindowTitle }
        let near = items.filter { $0.inPage && abs($0.center.y - bar.center.y) < 90 }.flatMap { secs($0.label) } + secs(AX.string(bar.element, "AXValueDescription"))
        // "5:10" and "28:50 left", or "5:10 / 34:00".
        if now > 0.5, let a = near.min(), let b = near.max(), b > 60 {
            for end in [b, a + b] where abs(a / end * 100 - now) < 1.5 { learned = (title, end); return (now / 100 * end, end) }
        }
        if let l = learned, l.title == title { return (now / 100 * l.end, l.end) }
        func value() async -> Double { await MainActorHop.run { (AX.attr(bar.element, kAXValueAttribute) as? NSNumber)?.doubleValue ?? 0 } }
        let from = await value(), t0 = Date()
        for _ in 0..<3 { _ = Input.press("right"); try? await Task.sleep(nanoseconds: 250_000_000) }
        try? await Task.sleep(nanoseconds: 900_000_000)
        let to = await value(), moved = 30 + Date().timeIntervalSince(t0)
        guard to - from > 0.05 else { return nil }
        let end = moved / (to - from) * 100
        learned = (title, end)
        Trace.log("seek_learned", ["from": from, "to": to, "end": end])
        return (to / 100 * end, end)
    }

    static func clock(_ s: Double) -> String {
        let t = Int(max(0, s))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }

    /// `by` seconds from here, or `to` a time from the start.
    static func run(by: Double?, to: Double?) async -> String {
        let home = CGEvent(source: nil)?.location
        defer {
            if let h = home { CGWarpMouseCursorPosition(h); CGAssociateMouseAndMouseCursorPosition(1) }
            Input.restoreThrough()
        }
        guard let b = await bar() else {
            return "✗ NOT DONE: no video with a time bar was found on this page (an ad may be playing, or the video is not open)."
        }
        let want = to ?? (b.now + (by ?? 0))
        Trace.log("seek", ["now": b.now, "end": b.end, "want": want])
        if want >= b.end { return "✗ NOT DONE: the video is only \(clock(b.end)) long and is at \(clock(b.now)), so it can't go to \(clock(want)). Tell the user." }
        let target = max(0, want)
        let f = b.item.frame
        await MainActorHop.run { Input.click(CGPoint(x: f.minX + f.width * CGFloat(target / b.end), y: f.midY)) }
        try? await Task.sleep(nanoseconds: 700_000_000)
        guard let after = await bar() else { return "NOT CONFIRMED: pressed the time bar at \(clock(target)), but could not read the time afterwards" }
        // Loose enough for a long film's bar, never so loose that a video
        // that did not move counts as moved. It may also play on meanwhile.
        let slack = min(max(4, b.end / Double(f.width) * 4), max(1, abs(target - b.now) / 2))
        let off = after.now - target
        if after.end == b.end, off >= -slack, off <= slack + 3 { return "✓ SEEN ON SCREEN: the video is now at \(clock(after.now)) of \(clock(after.end)) (it was at \(clock(b.now)))" }
        return "✗ NOT DONE: the video is at \(clock(after.now)), not \(clock(target))"
    }
}
