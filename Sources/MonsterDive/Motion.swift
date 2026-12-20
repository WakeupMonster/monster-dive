import AppKit
import ScreenCaptureKit

/// Is something moving on screen (a playing video)? Two small grey
/// captures half a second apart; the share of pixels that changed.
enum Motion {
    static func gray(_ jpeg: Data) -> [UInt8]? {
        guard let src = NSBitmapImageRep(data: jpeg)?.cgImage else { return nil }
        let w = 160, h = 90
        var px = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.draw(src, in: CGRect(x: 0, y: 0, width: w, height: h))
        return px
    }

    /// Share (0-1) of the screen that changed between two looks, or nil when
    /// the screen can't be captured.
    static func moving() async -> Double? {
        guard let a = await Screen.jpeg(maxWidth: 640), let ga = gray(a) else { return nil }
        try? await Task.sleep(nanoseconds: 500_000_000)
        guard let b = await Screen.jpeg(maxWidth: 640), let gb = gray(b) else { return nil }
        var changed = 0
        for i in 0..<min(ga.count, gb.count) where abs(Int(ga[i]) - Int(gb[i])) > 14 { changed += 1 }
        return Double(changed) / Double(ga.count)
    }

    static let threshold = 0.004

    /// Pause or play, then look at the screen to check it really happened.
    static func mediaVerified(play: Bool) async -> String {
        let want = play ? "playing" : "paused"
        let m0 = await moving()
        Trace.log("motion", ["before": m0 ?? -1])
        if let m = m0, play == (m > threshold) {
            return "already \(want): the screen shows it (nothing sent)"
        }
        for attempt in 1...2 {
            _ = Input.media("play_pause")
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard let m1 = await moving() else { return "sent \(want), but could not look at the screen to check" }
            Trace.log("motion", ["after": m1, "attempt": attempt])
            if play == (m1 > threshold) {
                return "✓ SEEN ON SCREEN: video is \(want) now"
            }
            if m0 == nil || (m0! <= threshold && !play) {
                return "sent pause, but no moving video is visible on screen, so it can't be confirmed"
            }
        }
        return "✗ NOT CONFIRMED: after pressing twice the screen still does not look \(want). Say so and offer to try clicking the player"
    }
}
