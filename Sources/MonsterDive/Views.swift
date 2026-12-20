import AppKit
import SwiftUI

enum Brand {
    static let orange = Color(red: 1, green: 0.384, blue: 0.141)       // #FF6224
    static let ink = Color(red: 0.169, green: 0.102, blue: 0.078)      // #2B1A14
    static let cream = Color(red: 1, green: 0.992, blue: 0.941)        // #FFFDF0
}

/// The floating pill at the top of the screen. It never takes focus.
struct PillView: View {
    @ObservedObject var c: Controller

    var title: String {
        if let p = c.problem { return p }
        switch c.phase {
        case .off: return "Hold ⌥Space to talk · tap for hands-free"
        case .connecting: return "Connecting…"
        case .listening:
            if !c.heard.isEmpty { return c.heard }
            if c.mode == .handsFree { return "Listening… say “bas” or tap ⌥Space to stop" }
            return c.micOpen ? "Listening… let go to send" : "Hold ⌥Space to talk"
        case .working: return c.action.isEmpty ? "Working…" : c.action
        case .speaking: return c.said.isEmpty ? "…" : c.said
        case .error: return c.problem ?? "Something went wrong"
        }
    }

    var subtitle: String? {
        switch c.phase {
        case .working where !c.heard.isEmpty: return "“\(c.heard)”"
        case .speaking where !c.heard.isEmpty: return "“\(c.heard)”"
        default: return nil
        }
    }

    var dot: Color {
        switch c.phase {
        case .off: return Brand.ink.opacity(0.3)
        case .connecting: return .yellow
        case .listening: return Brand.orange
        case .working: return .blue
        case .speaking: return .green
        case .error: return .red
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(dot.opacity(0.25))
                    .frame(width: 26 + CGFloat(c.phase == .listening ? c.level * 24 : 0),
                           height: 26 + CGFloat(c.phase == .listening ? c.level * 24 : 0))
                Circle().fill(dot).frame(width: 14, height: 14)
                    .overlay(Circle().stroke(Brand.ink, lineWidth: 1.5))
            }
            .frame(width: 34, height: 34)
            .animation(.easeOut(duration: 0.08), value: c.level)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Brand.ink).lineLimit(2)
                if let s = subtitle {
                    Text(s).font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .foregroundStyle(Brand.ink.opacity(0.6)).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(width: 380, alignment: .leading)
        .background(Capsule().fill(Brand.cream))
        .overlay(Capsule().stroke(Brand.ink, lineWidth: 2))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        .padding(10)
        .contentShape(Capsule())
        .onTapGesture { c.toggle() }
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
