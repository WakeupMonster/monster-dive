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

    /// Small notch while nothing is happening; the full pill while a
    /// session runs or there is a problem to read.
    var expanded: Bool { c.on || c.phase == .error }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                Capsule()
                    .fill(Color(red: 0.03, green: 0.025, blue: 0.02).opacity(0.94))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                if expanded {
                    Scanlines().clipShape(Capsule()).opacity(0.9)
                    full.transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                } else {
                    HStack(spacing: 7) {
                        PixelArrowView(cell: 0.95).shadow(color: Brand.orange.opacity(0.75), radius: 2.5)
                        Text("Dive").font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.85))
                    }
                    .frame(maxHeight: .infinity)
                    .transition(.opacity)
                }
            }
            .frame(width: expanded ? 400 : 84, height: expanded ? 58 : 28)
            .contentShape(Capsule())
            .onTapGesture { c.toggle() }
            .help(expanded ? "" : "Dive · hold ⌥Space to talk, tap for hands-free")
            Spacer(minLength: 0)
        }
        .frame(width: 440, height: 90, alignment: .top)
        .animation(.spring(response: 0.38, dampingFraction: 0.82), value: expanded)
    }

    var full: some View {
        HStack(spacing: 11) {
            lead.frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(c.phase == .error ? Color(red: 1, green: 0.55, blue: 0.5) : .white)
                    .lineLimit(2)
                if let s = subtitle {
                    Text(s).font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .foregroundStyle(Color(red: 0.79, green: 0.75, blue: 0.71)).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if c.on {
                Button { c.stop() } label: {
                    ZStack {
                        Circle().fill(Color.white.opacity(0.13))
                        Rectangle().fill(.white).frame(width: 9, height: 9)
                    }.frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .help("Stop")
            }
        }
        .padding(.leading, 16).padding(.trailing, 12).padding(.top, 10).padding(.bottom, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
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
