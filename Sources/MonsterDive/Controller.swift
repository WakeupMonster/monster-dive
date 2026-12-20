import AppKit
import AVFoundation

/// Runs a voice session: microphone, Gemini Live, tools, and what the pill shows.
@MainActor
final class Controller: ObservableObject {
    enum Phase: String { case off, connecting, listening, working, speaking, error }

    @Published var phase: Phase = .off
    @Published var heard = ""
    @Published var said = ""
    @Published var action = ""
    @Published var level: Float = 0
    @Published var problem: String?

    private let audio = Audio()
    private var live: Live?
    private var idleTimer: Timer?

    static let modelKey = "model", voiceKey = "voice", keyAccount = "GEMINI_API_KEY"
    static let defaultModel = "gemini-4-live", defaultVoice = "Kore"
    var model: String { UserDefaults.standard.string(forKey: Self.modelKey) ?? Self.defaultModel }
    var voice: String { UserDefaults.standard.string(forKey: Self.voiceKey) ?? Self.defaultVoice }
    var hasKey: Bool { !(Keychain.read(Self.keyAccount) ?? "").isEmpty }

    var on: Bool { phase != .off && phase != .error }

    func toggle() { on ? stop() : start() }

    func start() {
        guard let key = Keychain.read(Self.keyAccount), !key.isEmpty else {
            show(problem: "Add your Gemini API key in Settings first.")
            AppDelegate.shared?.openSettings()
            return
        }
        problem = nil; heard = ""; said = ""; action = ""
        phase = .connecting
        Trace.log("session_start", ["model": model, "voice": voice, "ax": AX.trusted, "screen": Screen.canCapture])
        let l = Live(key: key, model: model, voice: voice)
        live = l
        l.onState = { [weak self] s in
            guard let self else { return }
            switch s {
            case .ready: self.phase = .listening; self.bumpIdle()
            case .closed: if self.phase != .error { self.stop(silent: true) }
            case .connecting: break
            }
        }
        l.onAudio = { [weak self] pcm in
            guard let self else { return }
            self.audio.play(pcm)
            if self.phase != .working { self.phase = .speaking }
        }
        l.onInterrupted = { [weak self] in self?.audio.interrupt() }
        l.onHeard = { [weak self] t in self?.heard = t; self?.said = ""; self?.bumpIdle() }
        l.onSaid = { [weak self] t in self?.said += t }
        l.onTool = { [weak self] name, args in
            self?.phase = .working
            self?.action = Self.describe(name, args)
            self?.bumpIdle()
        }
        l.onTurnDone = { [weak self] in
            guard let self else { return }
            self.phase = .listening
            self.action = ""
            self.heard = ""
        }
        l.onError = { [weak self] why in self?.show(problem: Self.friendly(why)) }
        audio.onMic = { [weak l] pcm in l?.sendAudio(pcm) }
        audio.onLevel = { [weak self] v in DispatchQueue.main.async { self?.level = v } }
        do { try audio.start() } catch {
            show(problem: "Microphone unavailable: \(error.localizedDescription)")
            return
        }
        l.connect()
    }

    func stop(silent: Bool = false) {
        idleTimer?.invalidate()
        audio.stop()
        live?.close()
        live = nil
        if !silent { Trace.log("session_stop") }
        phase = .off
        level = 0
    }

    /// Typed request (dev inbox or future text field).
    func typed(_ text: String) {
        if !on { start() }
        heard = text
        Task {
            for _ in 0..<50 where live?.state != .ready { try? await Task.sleep(nanoseconds: 100_000_000) }
            live?.sendText(text)
        }
    }

    private func show(problem p: String) {
        stop(silent: true)
        problem = p
        phase = .error
        Trace.log("problem", ["text": p])
    }

    /// The session closes itself after 3 quiet minutes, so the mic is never left open.
    private func bumpIdle() {
        idleTimer?.invalidate()
        idleTimer = Timer.scheduledTimer(withTimeInterval: 180, repeats: false) { [weak self] _ in
            Task { @MainActor in
                Trace.log("idle_stop")
                self?.stop()
            }
        }
    }

    static func describe(_ name: String, _ a: [String: Any]) -> String {
        func s(_ k: String) -> String { (a[k] as? String) ?? "" }
        switch name {
        case "open_app": return "Opening \(s("name"))"
        case "open_url": return "Opening \(s("url"))"
        case "search": return "Searching \(s("site")) for \(s("query"))"
        case "look": return "Looking at the screen"
        case "click": return "Clicking \(s("target"))"
        case "click_at": return "Clicking"
        case "type_text": return "Typing \(s("text").prefix(30))"
        case "press_keys": return "Pressing \(s("keys"))"
        case "scroll": return "Scrolling \(s("direction"))"
        default: return name
        }
    }

    static func friendly(_ why: String) -> String {
        let w = why.lowercased()
        if w.contains("api key") || w.contains("api_key") || w.contains("permission denied") || w.contains("1008") {
            return "Gemini refused the key. Check it in Settings."
        }
        if w.contains("model") && (w.contains("not found") || w.contains("not supported")) {
            return "Gemini doesn't know the model name. Change it in Settings."
        }
        return "Voice connection dropped. Press ⌥Space to start again."
    }
}
