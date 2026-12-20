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

    var body: some View {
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
                        Circle().fill(Color.white.opacity(0.12))
                        Rectangle().fill(.white).frame(width: 9, height: 9)
                    }.frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .help("Stop")
            }
        }
        .padding(.leading, 12).padding(.trailing, 9).padding(.vertical, 8)
        .frame(width: 400, alignment: .leading)
        .background(
            ZStack {
                Capsule().fill(Color(red: 0.05, green: 0.04, blue: 0.03).opacity(0.94))
                Scanlines().clipShape(Capsule())
                Capsule().strokeBorder(Color.white.opacity(0.09), lineWidth: 1)
            }
        )
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
        .padding(10)
        .contentShape(Capsule())
        .onTapGesture { c.toggle() }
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
    let voices = ["Kore", "Aoede", "Leda", "Zephyr", "Puck", "Charon", "Fenrir", "Orus"]

    var body: some View {
        Form {
            Section("Gemini") {
                HStack {
                    if reveal {
                        TextField("Gemini API key (starts with AIza…)", text: $key)
                    } else {
                        SecureField("Gemini API key (starts with AIza…)", text: $key)
                    }
                    Button { reveal.toggle() } label: { Image(systemName: reveal ? "eye.slash" : "eye") }
                        .buttonStyle(.borderless).help(reveal ? "Hide the key" : "Show the key")
                }
                HStack {
                    Button("Paste") {
                        key = (NSPasteboard.general.string(forType: .string) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        note = key.isEmpty ? "The clipboard has no text. Copy the key first." : "Pasted \(key.count) characters. Click Save key."
                    }
                    Button("Save key") { save() }.keyboardShortcut(.defaultAction)
                    Spacer()
                    Button("Remove") { Keychain.delete(Controller.keyAccount); note = "Key removed."; refresh.toggle() }
                }
                Text(note.isEmpty ? (c.hasKey ? "A key is saved in the Keychain." : "No key saved yet.") : note)
                    .font(.caption).foregroundStyle(note.hasPrefix("Saved") || (note.isEmpty && c.hasKey) ? .green : .secondary)
                    .id(refresh)
                TextField("Live model", text: $model)
                Picker("Voice", selection: $voice) { ForEach(voices, id: \.self) { Text($0) } }
            }
            Section("Permissions") {
                row("Accessibility (to click and type)", ok: AX.trusted) {
                    let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                    _ = AXIsProcessTrustedWithOptions(opts)
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                }
                row("Screen Recording (to look)", ok: Screen.canCapture) {
                    CGRequestScreenCaptureAccess()
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                }
                row("Microphone", ok: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized) {
                    AVCaptureDevice.requestAccess(for: .audio) { _ in }
                }
            }
            Section("Logs") {
                Button("Show trace log in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Trace.file]) }
                Text("Every request, action, result and timing is written to ~/Library/Logs/Monster Dive/trace.jsonl, on this Mac only.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 470)
    }

    func save() {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { note = "The field is empty. Click Paste, or press ⌘V in the field."; return }
        if Keychain.save(Controller.keyAccount, k) {
            key = ""
            note = "Saved. Press ⌥Space and talk." + (k.hasPrefix("AIza") ? "" : " (This doesn't look like a Gemini key: they usually start with AIza.)")
            Trace.log("key_saved", ["length": k.count])
        } else {
            note = "Couldn't save to the Keychain. Try again."
        }
        refresh.toggle()
    }

    func row(_ title: String, ok: Bool, fix: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle").foregroundStyle(ok ? .green : .orange)
            Text(title)
            Spacer()
            if !ok { Button("Allow", action: fix) }
        }
    }
}

import AVFoundation
