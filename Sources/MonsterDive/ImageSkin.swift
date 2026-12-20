import AppKit
import SwiftUI

/// A character drawn from a picture (Resources/skins/<name>.png, transparent
/// background) instead of pixels. skins/<name>.json says where the eyes and
/// mouth are, as fractions of the picture: {"eyes": [[0.4,0.42],[0.6,0.42]], "mouth": [0.5,0.62], "eyeSize": 0.06}
struct ImageSkin {
    let image: NSImage
    let eyes: [CGPoint]
    let mouth: CGPoint?
    let eyeSize: CGFloat

    static func load(_ skin: Skin) -> ImageSkin? {
        guard let url = Bundle.main.url(forResource: skin.rawValue, withExtension: "png", subdirectory: "skins"),
              let img = NSImage(contentsOf: url) else { return nil }
        var eyes: [CGPoint] = [], mouth: CGPoint?, size: CGFloat = 0.06
        if let j = Bundle.main.url(forResource: skin.rawValue, withExtension: "json", subdirectory: "skins"),
           let data = try? Data(contentsOf: j),
           let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            eyes = ((o["eyes"] as? [[Double]]) ?? []).compactMap { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil }
            if let m = o["mouth"] as? [Double], m.count == 2 { mouth = CGPoint(x: m[0], y: m[1]) }
            if let s = o["eyeSize"] as? Double { size = s }
        }
        return ImageSkin(image: img, eyes: eyes, mouth: mouth, eyeSize: size)
    }
}

/// Animates a picture character: breathing, a hop when done, eyes that glow
/// with the mood and the voice, and a light behind the mouth while it talks.
struct ImageSkinView: View {
    let art: ImageSkin
    var skin: Skin
    var mood: BitView.Mood
    var level: Float = 0
    var height: CGFloat = 62

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            let aspect = art.image.size.width / max(1, art.image.size.height)
            let w = height * aspect
            ZStack(alignment: .topLeading) {
                Image(nsImage: art.image).resizable().interpolation(.high).frame(width: w, height: height)
                ForEach(Array(art.eyes.enumerated()), id: \.offset) { i, e in
                    let a = eyeGlow(t: t, index: i, x: e.x)
                    Circle()
                        .fill(RadialGradient(colors: [eyeColor.opacity(a), eyeColor.opacity(0)], center: .center, startRadius: 0, endRadius: art.eyeSize * height))
                        .frame(width: art.eyeSize * height * 2, height: art.eyeSize * height * 2)
                        .position(x: e.x * w, y: e.y * height)
                        .blendMode(.plusLighter)
                }
                // Blink: the glow switches off for a moment, like the pixel faces.
                if blinking(t) {
                    ForEach(Array(art.eyes.enumerated()), id: \.offset) { _, e in
                        Capsule().fill(Color(red: 0.17, green: 0.18, blue: 0.19))
                            .frame(width: art.eyeSize * height * 1.9, height: art.eyeSize * height * 0.9)
                            .position(x: e.x * w, y: e.y * height)
                    }
                }
                if let m = art.mouth, mood == .speaking {
                    let a = 0.35 + 0.35 * (sin(t * 18) + 1) / 2
                    Capsule().fill(eyeColor.opacity(a)).blur(radius: 2)
                        .frame(width: height * 0.16, height: height * 0.035)
                        .position(x: m.x * w, y: m.y * height)
                        .blendMode(.plusLighter)
                }
            }
            .frame(width: w, height: height)
            // breathing, and a little hop when a task is done
            .scaleEffect(1 + 0.014 * sin(t * 2.2), anchor: .bottom)
            .rotationEffect(.degrees(mood == .working ? 2.5 * sin(t * 9) : 1.2 * sin(t * 0.9)), anchor: .bottom)
            .offset(y: mood == .done ? -4 * abs(sin(t * 6)) : 0)
        }
        .accessibilityLabel(skin.title)
    }

    /// A short blink every few seconds while idle or listening.
    func blinking(_ t: Double) -> Bool {
        guard mood == .idle || mood == .listening else { return false }
        let phase = t.truncatingRemainder(dividingBy: 3.7)
        return phase < 0.13 || (phase > 0.32 && phase < 0.42 && Int(t / 3.7) % 3 == 0)
    }

    var eyeColor: Color {
        switch mood {
        case .error: return Color(red: 1, green: 0.2, blue: 0.15)
        case .done: return .white
        default: return skin.eyes
        }
    }

    func eyeGlow(t: Double, index: Int, x: CGFloat) -> Double {
        switch mood {
        case .idle: return 0.35 + 0.15 * sin(t * 1.5)
        case .listening: return 0.45 + 0.55 * Double(min(1, level * 3))
        case .thinking: return 0.3 + 0.7 * max(0, sin(t * 6 + Double(index) * .pi))
        case .working, .speaking: return 0.85
        case .done: return 0.9
        case .error: return 0.9
        }
    }
}
