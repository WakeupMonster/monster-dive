import SwiftUI

/// Characters Dive can appear as. Bit is ours; Iron and Doom are retro
/// pixel fan-art skins (helmet and mask only, no real person's face).
enum Skin: String, CaseIterable, Identifiable {
    case bit, iron, doom
    var id: String { rawValue }

    var title: String {
        switch self {
        case .bit: return "Bit"
        case .iron: return "Iron"
        case .doom: return "Doctor Doom"
        }
    }

    var blurb: String {
        switch self {
        case .bit: return "The little CRT TV · calm, Jarvis-like"
        case .iron: return "Red-gold helmet · crisp, witty suit AI"
        case .doom: return "Iron mask and green hood · grand villain who calls you Sir"
        }
    }

    /// A voice that suits the character (picked when you choose it).
    var voice: String {
        switch self {
        case .bit: return "Kore"
        case .iron: return "Puck"
        case .doom: return "Charon"
        }
    }

    func persona(name: String) -> String {
        switch self {
        case .bit:
            return ""
        case .iron:
            return """
            Character: you are the onboard AI of a red-and-gold armoured suit: crisp, quick, a little witty, always loyal. \
            Examples: "Suit's on it, \(name). YouTube is up." / "Ho gaya \(name), suit ne YouTube khol diya."
            """
        case .doom:
            return """
            Character: you are Doctor Doom, a grand, theatrical supervillain monarch in an iron mask. You call yourself "Doctor Doom" in the third person, \
            you are proud and dramatic, yet you serve the user loyally and always call them \(name). One short sentence only. \
            Write Hindi words in Latin letters (Hinglish), never in Devanagari. \
            Examples: "Doctor Doom has opened YouTube, \(name)." / "It is done. Doctor Doom does not fail, \(name)." / "Ho gaya \(name), Doctor Doom ne YouTube khol diya." / "Doctor Doom ne search kar diya, \(name). Aur kuch?"
            """
        }
    }

    /// Pixel grid (16 x 18) and its palette. E = eyes, K = mouth: both follow the mood.
    var grid: [String] {
        switch self {
        case .bit: return []
        case .iron: return [
            "....rrrrrrrr....",
            "...rRRRRRRRRr...",
            "..rRRRRRRRRRRr..",
            ".rRRRYYYYYYRRRr.",
            ".rRRYYYYYYYYRRr.",
            ".rRYYYYYYYYYYRr.",
            ".rRYEEEYYEEEYRr.",
            ".rRYYYYYYYYYYRr.",
            ".rRRYYYYYYYYRRr.",
            ".rRRYYYyyYYYRRr.",
            ".rRRRYKKKKYRRRr.",
            "..rRRYYYYYYRRr..",
            "...rRRRRRRRRr...",
            "..rrRRRRRRRRrr..",
            ".rRRRRRRRRRRRRr.",
            "rRRRRRRAARRRRRRr",
            "rRRRRRAAAARRRRRr",
            ".rrrrrrrrrrrrrr.",
        ]
        case .doom: return [
            "....gggggggg....",
            "...gGGGGGGGGg...",
            "..gGGGGGGGGGGg..",
            ".gGGmMMMMMMmGGg.",
            ".gGmMMMMMMMMmGg.",
            ".gGMMMMMMMMMMGg.",
            ".gGMEEMMMMEEMGg.",
            ".gGMMMMMMMMMMGg.",
            ".gGmMMMmmMMMmGg.",
            ".gGMMMMMMMMMMGg.",
            ".gGMMKKKKKKMMGg.",
            ".gGmMKMKMKMMmGg.",
            ".gGGmMMMMMMmGGg.",
            "ggGGGmmmmmmGGGgg",
            "gGGGGGGGGGGGGGGg",
            "gGGGmmGGGGmmGGGg",
            "gGGGGGGGGGGGGGGg",
            ".gggggggggggggg.",
        ]
        }
    }

    var palette: [Character: Color] {
        switch self {
        case .bit: return [:]
        case .iron: return [
            "R": Color(red: 0.78, green: 0.06, blue: 0.13), "r": Color(red: 0.42, green: 0.03, blue: 0.08),
            "Y": Color(red: 0.95, green: 0.72, blue: 0.2), "y": Color(red: 0.7, green: 0.5, blue: 0.08),
            "A": Color(red: 0.6, green: 0.9, blue: 1), "K": Color(red: 0.25, green: 0.18, blue: 0.07),
        ]
        case .doom: return [
            "G": Color(red: 0.18, green: 0.42, blue: 0.23), "g": Color(red: 0.1, green: 0.26, blue: 0.14),
            "M": Color(red: 0.74, green: 0.77, blue: 0.8), "m": Color(red: 0.47, green: 0.52, blue: 0.56),
            "K": Color(red: 0.08, green: 0.08, blue: 0.09),
        ]
        }
    }

    /// Eye colour at rest (it brightens and shifts with the mood).
    var eyes: Color {
        switch self {
        case .bit: return Brand.orange
        case .iron: return Color(red: 0.88, green: 0.97, blue: 1)
        case .doom: return Color(red: 0.4, green: 1, blue: 0.5)
        }
    }
}

/// Draws a skin's pixel sprite with its eyes and mouth following the mood.
struct SkinView: View {
    var skin: Skin
    var mood: BitView.Mood
    var level: Float = 0
    var cell: CGFloat = 3

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.15)) { tl in
            let tick = Int(tl.date.timeIntervalSinceReferenceDate / 0.15)
            Canvas { ctx, _ in draw(ctx, tick: tick) }
                .frame(width: 16 * cell, height: 18 * cell)
        }
        .accessibilityLabel(skin.title)
    }

    func eyeColor(tick: Int, column x: Int) -> Color {
        switch mood {
        case .error: return Color(red: 1, green: 0.25, blue: 0.2)
        case .idle: return tick % 20 == 0 ? Color.black : skin.eyes.opacity(0.85)
        case .listening: return skin.eyes.opacity(0.55 + 0.45 * Double(min(1, level * 3)))
        case .thinking:
            // the glow scans left and right across the eye slits
            let scan = [5, 6, 9, 10, 9, 6][tick % 6]
            return abs(x - scan) <= 1 ? skin.eyes : skin.eyes.opacity(0.35)
        case .working: return skin.eyes
        case .speaking: return skin.eyes
        case .done: return Color.white
        }
    }

    func draw(_ ctx: GraphicsContext, tick: Int) {
        let pal = skin.palette
        for (y, row) in skin.grid.enumerated() {
            for (x, ch) in row.enumerated() where ch != "." {
                var color: Color?
                switch ch {
                case "E": color = eyeColor(tick: tick, column: x)
                case "K":
                    // the mouth flickers while it talks
                    if mood == .speaking && tick % 2 == 0 { color = skin.eyes.opacity(0.9) } else { color = pal["K"] }
                default: color = pal[ch]
                }
                guard let c = color else { continue }
                ctx.fill(Path(CGRect(x: CGFloat(x) * cell, y: CGFloat(y) * cell, width: cell + 0.6, height: cell + 0.6)), with: .color(c))
            }
        }
        // a soft glow over the eyes, like light from inside the mask
        if mood != .idle {
            for (y, row) in skin.grid.enumerated() {
                for (x, ch) in row.enumerated() where ch == "E" {
                    let rect = CGRect(x: (CGFloat(x) - 0.6) * cell, y: (CGFloat(y) - 0.6) * cell, width: cell * 2.2, height: cell * 2.2)
                    ctx.fill(Path(ellipseIn: rect), with: .color(eyeColor(tick: tick, column: x).opacity(0.22)))
                }
            }
        }
    }
}
