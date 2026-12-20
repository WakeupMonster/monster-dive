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
        case .off: return "Hold ⌥Space to talk"
        case .connecting: return "Waking up…"
        case .listening:
            if !c.heard.isEmpty { return c.heard }
            if c.mode == .handsFree { return "Listening…" }
            return c.micOpen ? "Listening… let go to send" : "Hold ⌥Space to talk"
        case .working: return c.action.isEmpty ? "Working…" : c.action
        case .speaking: return c.said.isEmpty ? "…" : c.said
        case .error: return c.problem ?? "Something went wrong"
        }
    }

    var subtitle: String? {
        switch c.phase {
        case .off: return "Tap for hands-free · say “bas” to stop"
        case .listening where c.mode == .handsFree && c.heard.isEmpty: return "Hands-free · say “bas” or tap ⌥Space to stop"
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
        if !c.on { return hover ? "Hold ⌥Space to talk · tap for hands-free" : nil }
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

struct SettingsView: View {
    @ObservedObject var c: Controller
    @State private var key = ""
    @State private var reveal = false
    @State private var note = ""
    @State private var refresh = false
    @AppStorage(Controller.modelKey) private var model = Controller.defaultModel
    @AppStorage(Controller.voiceKey) private var voice = Controller.defaultVoice
    @AppStorage(Controller.callMeKey) private var callMe = "Sir"
    @AppStorage(Controller.languageKey) private var language = "auto"
    @AppStorage(Controller.skinKey) private var skinName = "bit"

    static let voices: [(String, String)] = [
        ("Charon", "Deep, calm male · the Jarvis pick"), ("Orus", "Firm, steady male"),
        ("Puck", "Upbeat, friendly male"), ("Fenrir", "Lively, energetic male"),
        ("Kore", "Firm, clear female · current"), ("Aoede", "Light, breezy female"),
        ("Leda", "Young, bright female"), ("Zephyr", "Soft, bright female"),
    ]
    static let bg = Color(red: 0.06, green: 0.05, blue: 0.04)
    static let card = Color(red: 0.11, green: 0.09, blue: 0.08)
    static let dim = Color(red: 0.72, green: 0.67, blue: 0.63)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                section("Character") {
                    HStack(spacing: 12) {
                        ForEach(Skin.allCases) { k in skinCard(k) }
                    }
                    Text((Skin(rawValue: skinName) ?? .bit).blurb + ". Picking one also picks its voice; change the voice below if you like.")
                        .font(.caption).foregroundStyle(Self.dim)
                }
                section("Voice") {
                    VStack(spacing: 6) {
                        ForEach(Self.voices, id: \.0) { v in voiceRow(v.0, v.1) }
                    }
                    HStack(spacing: 10) {
                        Text("Call me").font(.callout).foregroundStyle(Self.dim)
                        TextField("Sir", text: $callMe).textFieldStyle(.roundedBorder).frame(width: 90)
                        Picker("", selection: $language) {
                            Text("Match my language").tag("auto")
                            Text("Always English").tag("english")
                            Text("Always Hinglish").tag("hinglish")
                        }
                        .labelsHidden().frame(width: 180)
                        Spacer()
                        Button { c.testVoice() } label: { Label("Test voice", systemImage: "play.fill") }
                            .buttonStyle(OrangeButton()).disabled(!c.hasKey)
                    }
                    Text("Takes effect on the next ⌥Space. Test voice uses about 4,000 tokens.").font(.caption).foregroundStyle(Self.dim)
                }
                section("Talking") {
                    keyRow("Hold ⌥ Space", "talk, let go to send. The mic is off otherwise.")
                    keyRow("Tap ⌥ Space", "hands-free on; tap again to stop.")
                    keyRow("Say “bas”", "or “stop listening”: it says goodbye and turns the mic off.")
                    keyRow("Stop button", "on the pill stops everything at once.")
                }
                section("Usage today") {
                    let t = c.todayTokens
                    HStack(alignment: .firstTextBaseline, spacing: 18) {
                        stat("\(t.formatted())", "tokens")
                        stat("≈ ₹\(String(format: "%.1f", Double(t) * 0.000075))", "estimated")
                        stat("\(c.todaySessions)", "sessions")
                    }
                    Text("Estimate at about ₹0.075 per 1,000 tokens (Gemini Live text rates). Push-to-talk keeps it low.").font(.caption).foregroundStyle(Self.dim)
                }
                section("Gemini key") {
                    HStack {
                        Group {
                            if reveal { TextField("Gemini API key (starts with AIza…)", text: $key) }
                            else { SecureField("Gemini API key (starts with AIza…)", text: $key) }
                        }.textFieldStyle(.roundedBorder)
                        Button { reveal.toggle() } label: { Image(systemName: reveal ? "eye.slash" : "eye") }.buttonStyle(.borderless)
                    }
                    HStack {
                        Button("Paste") {
                            key = (NSPasteboard.general.string(forType: .string) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            note = key.isEmpty ? "The clipboard has no text." : "Pasted \(key.count) characters. Click Save key."
                        }
                        Button("Save key") { save() }.buttonStyle(OrangeButton())
                        Spacer()
                        Button("Remove") { Keychain.delete(Controller.keyAccount); note = "Key removed."; refresh.toggle() }
                    }
                    Text(note.isEmpty ? (c.hasKey ? "● A key is saved in the Keychain." : "No key saved yet.") : note)
                        .font(.caption).foregroundStyle(c.hasKey && note.isEmpty ? Color.green : Self.dim).id(refresh)
                    field("Live model", text: $model, width: 220)
                }
                section("Permissions") {
                    perm("Accessibility", "to click and type", AX.trusted) {
                        let o = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                        _ = AXIsProcessTrustedWithOptions(o)
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                    }
                    perm("Screen Recording", "to look at the screen", Screen.canCapture) {
                        CGRequestScreenCaptureAccess()
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                    }
                    perm("Microphone", "to hear you", AVCaptureDevice.authorizationStatus(for: .audio) == .authorized) {
                        AVCaptureDevice.requestAccess(for: .audio) { _ in }
                    }
                }
                section("Logs") {
                    HStack {
                        Text("Every request, action, result and timing, on this Mac only.").font(.callout).foregroundStyle(Self.dim)
                        Spacer()
                        Button("Show trace") { NSWorkspace.shared.activateFileViewerSelecting([Trace.file]) }
                    }
                }
            }
            .padding(20)
        }
        .frame(width: 520, height: 680)
        .background(Self.bg)
        .preferredColorScheme(.dark)
        .tint(Brand.orange)
    }

    var header: some View {
        HStack(spacing: 12) {
            PixelArrowView(cell: 2).shadow(color: Brand.orange.opacity(0.7), radius: 4)
            VStack(alignment: .leading, spacing: 2) {
                Text("Dive").font(.system(size: 24, weight: .bold, design: .rounded)).foregroundStyle(.white)
                Text("Talk to your Mac. Monster Dive \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")")
                    .font(.callout).foregroundStyle(Self.dim)
            }
            Spacer()
        }
        .padding(.bottom, 4)
    }

    func section<V: View>(_ title: String, @ViewBuilder _ body: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 13, weight: .bold, design: .rounded)).foregroundStyle(Brand.orange)
            body()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(Self.card))
    }

    func skinCard(_ k: Skin) -> some View {
        let on = skinName == k.rawValue
        return Button { skinName = k.rawValue; voice = k.voice } label: {
            VStack(spacing: 6) {
                Group {
                    if k == .bit { BitView(mood: on ? .done : .idle, scale: 1.2) }
                    else { SkinView(skin: k, mood: on ? .working : .idle, cell: 3.4) }
                }
                .frame(height: 64)
                Text(k.title).font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(.white)
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 12).fill(on ? Brand.orange.opacity(0.15) : Color.white.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(on ? Brand.orange : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
    }

    func voiceRow(_ name: String, _ desc: String) -> some View {
        let on = voice == name
        return Button { voice = name } label: {
            HStack(spacing: 10) {
                Circle().strokeBorder(on ? Brand.orange : Self.dim.opacity(0.5), lineWidth: 2)
                    .background(Circle().fill(on ? Brand.orange : .clear).padding(4))
                    .frame(width: 16, height: 16)
                Text(name).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).frame(width: 64, alignment: .leading)
                Text(desc).font(.callout).foregroundStyle(Self.dim)
                Spacer()
            }
            .padding(.vertical, 5).padding(.horizontal, 8)
            .background(RoundedRectangle(cornerRadius: 8).fill(on ? Brand.orange.opacity(0.12) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    func keyRow(_ k: String, _ what: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(k).font(.system(size: 12.5, weight: .semibold, design: .rounded)).foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 6).strokeBorder(Self.dim.opacity(0.5)))
                .frame(width: 120, alignment: .leading)
            Text(what).font(.callout).foregroundStyle(Self.dim)
        }
    }

    func stat(_ big: String, _ small: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(big).font(.system(size: 22, weight: .bold, design: .rounded)).foregroundStyle(.white)
            Text(small).font(.caption).foregroundStyle(Self.dim)
        }
    }

    func field(_ label: String, text: Binding<String>, width: CGFloat) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.callout).foregroundStyle(Self.dim)
            TextField(label, text: text).textFieldStyle(.roundedBorder).frame(width: width)
        }
    }

    func perm(_ title: String, _ why: String, _ ok: Bool, fix: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle").foregroundStyle(ok ? .green : Brand.orange)
            Text(title).foregroundStyle(.white)
            Text(why).font(.callout).foregroundStyle(Self.dim)
            Spacer()
            if !ok { Button("Allow", action: fix) }
        }
    }

    func save() {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { note = "The field is empty. Click Paste, or press ⌘V in the field."; return }
        if Keychain.save(Controller.keyAccount, k) {
            key = ""
            note = "Saved. Press ⌥Space and talk." + (k.hasPrefix("AIza") ? "" : " (Gemini keys usually start with AIza.)")
            Trace.log("key_saved", ["length": k.count])
        } else { note = "Couldn't save to the Keychain. Try again." }
        refresh.toggle()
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
