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
            if let best { return best }
        }
        return nil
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
