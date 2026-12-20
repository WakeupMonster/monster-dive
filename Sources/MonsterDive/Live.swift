import Foundation

/// One Gemini Live session: microphone audio streams in, the model's voice
/// and tool calls stream out over a single WebSocket.
final class Live: NSObject, URLSessionWebSocketDelegate {
    enum State: String { case connecting, ready, closed }

    static let instructions = """
    You are Monster Dive, a voice assistant that controls the user's Mac. The user speaks Hindi, English or Hinglish. \
    Speed matters most. When the user asks for something, act immediately with your tools, without talking first. \
    Rules:
    - Websites: open_url with the exact address. Site searches ("YouTube pe X search karo", "Amazon par X dhundo"): search in one step, never click a search box.
    - open_url and search already open a new browser tab: never press cmd+t before them ("naya tab kholo aur YouTube pe X search karo" is one search call).
    - Apps: open_app. To use something in the front window, click it by its visible name; call look only if you don't know what is on screen, then click by #number.
    - Names the user spells or says ("rajat dot ships") are text: "rajat.ships". Keep handles, emails and URLs exact.
    - Do several steps in a row without asking. Ask only before sending a message, posting, buying, paying or deleting.
    - After an action that changes the screen a lot, call look before clicking things on the new screen.
    - If a tool returns an error, try another way once (look, then click by number), then tell the user briefly.
    - When done, say one short sentence in the user's language ("Ho gaya, YouTube pe rajat.ships search kar diya."). No long explanations.
    """

    private var session: URLSession!
    private var socket: URLSessionWebSocketTask?
    private let key: String
    private let model: String
    private let voice: String
    private(set) var state: State = .closed
    private var resumeHandle: String?
    var onState: ((State) -> Void)?
    var onAudio: ((Data) -> Void)?
    var onInterrupted: (() -> Void)?
    var onHeard: ((String) -> Void)?
    var onSaid: ((String) -> Void)?
    var onTool: ((String, [String: Any]) -> Void)?
    var onTurnDone: (() -> Void)?
    var onError: ((String) -> Void)?

    // Latency tracking for the trace.
    private var lastHeardAt: Double?
    private var turnFirstOutput = false
    private var heardText = ""

    init(key: String, model: String, voice: String) {
        self.key = key
        self.model = model
        self.voice = voice
        super.init()
        session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
    }

    func connect() {
        var c = URLComponents(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")!
        c.queryItems = [URLQueryItem(name: "key", value: key)]
        socket = session.webSocketTask(with: c.url!)
        socket?.maximumMessageSize = 16 * 1024 * 1024
        set(.connecting)
        Trace.log("live_connect", ["model": model, "voice": voice])
        socket?.resume()
        send(setup())
        receive()
    }

    func close() {
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        set(.closed)
        Trace.log("live_close")
    }

    private func set(_ s: State) {
        state = s
        DispatchQueue.main.async { self.onState?(s) }
    }

    private func setup() -> [String: Any] {
        var setup: [String: Any] = [
            "model": "models/" + model,
            "generationConfig": [
                "responseModalities": ["AUDIO"],
                "speechConfig": ["voiceConfig": ["prebuiltVoiceConfig": ["voiceName": voice]]],
            ],
            "systemInstruction": ["parts": [["text": Live.instructions]]],
            "inputAudioTranscription": [:],
            "outputAudioTranscription": [:],
            "realtimeInputConfig": ["automaticActivityDetection": ["silenceDurationMs": 450]],
            "contextWindowCompression": ["slidingWindow": [:]],
            "tools": [["functionDeclarations": Tools.declarations]],
        ]
        setup["sessionResumption"] = resumeHandle.map { ["handle": $0] } ?? [:]
        return ["setup": setup]
    }

    func sendAudio(_ pcm: Data) {
        guard state == .ready else { return }
        send(["realtimeInput": ["audio": ["mimeType": "audio/pcm;rate=16000", "data": pcm.base64EncodedString()]]])
    }

    /// A typed request (from the pill's text field).
    func sendText(_ text: String) {
        guard state == .ready else { return }
        Trace.log("typed", ["text": text])
        lastHeardAt = Trace.now
        turnFirstOutput = false
        send(["clientContent": ["turns": [["role": "user", "parts": [["text": text]]]], "turnComplete": true]])
    }

    private func send(_ obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              let text = String(data: data, encoding: .utf8) else { return }
        socket?.send(.string(text)) { [weak self] err in
            if let err { self?.fail("send: \(err.localizedDescription)") }
        }
    }

    private func receive() {
        socket?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let err):
                if self.state != .closed { self.fail("receive: \(err.localizedDescription)") }
            case .success(let msg):
                var data: Data?
                switch msg {
                case .data(let d): data = d
                case .string(let s): data = s.data(using: .utf8)
                @unknown default: break
                }
                if let d = data, let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                    self.handle(obj)
                }
                self.receive()
            }
        }
    }

    private func fail(_ why: String) {
        Trace.log("live_error", ["error": why])
        set(.closed)
        DispatchQueue.main.async { self.onError?(why) }
    }

    private func firstOutput(_ kind: String) {
        guard !turnFirstOutput, let t = lastHeardAt else { return }
        turnFirstOutput = true
        Trace.log("latency", ["first": kind, "ms_after_speech": Int(Trace.now - t)])
    }

    private func handle(_ e: [String: Any]) {
        if e["setupComplete"] != nil {
            set(.ready)
            Trace.log("live_ready")
            return
        }
        if let u = e["sessionResumptionUpdate"] as? [String: Any], let h = u["newHandle"] as? String { resumeHandle = h }
        if e["goAway"] != nil { Trace.log("live_goaway") }
        if let err = e["error"] { fail("server: \(err)") }
        if let content = e["serverContent"] as? [String: Any] {
            if let t = content["inputTranscription"] as? [String: Any], let text = t["text"] as? String, !text.isEmpty {
                if heardText.isEmpty { turnFirstOutput = false }
                heardText += text
                lastHeardAt = Trace.now
                DispatchQueue.main.async { self.onHeard?(self.heardText) }
            }
            if content["interrupted"] as? Bool == true {
                Trace.log("interrupted")
                DispatchQueue.main.async { self.onInterrupted?() }
            }
            if let turn = content["modelTurn"] as? [String: Any], let parts = turn["parts"] as? [[String: Any]] {
                for p in parts {
                    if let inline = p["inlineData"] as? [String: Any], let b64 = inline["data"] as? String,
                       let pcm = Data(base64Encoded: b64) {
                        firstOutput("voice")
                        DispatchQueue.main.async { self.onAudio?(pcm) }
                    }
                }
            }
            if let t = content["outputTranscription"] as? [String: Any], let text = t["text"] as? String, !text.isEmpty {
                DispatchQueue.main.async { self.onSaid?(text) }
            }
            if content["turnComplete"] as? Bool == true {
                if !heardText.isEmpty { Trace.log("heard", ["text": heardText]) }
                heardText = ""
                Trace.log("turn_done")
                DispatchQueue.main.async { self.onTurnDone?() }
            }
        }
        if let call = e["toolCall"] as? [String: Any], let calls = call["functionCalls"] as? [[String: Any]] {
            firstOutput("tool")
            if !heardText.isEmpty { Trace.log("heard", ["text": heardText]); heardText = "" }
            Task { await self.runTools(calls) }
        }
        if let cancel = e["toolCallCancellation"] { Trace.log("tool_cancelled", ["ids": "\(cancel)"]) }
    }

    private func runTools(_ calls: [[String: Any]]) async {
        var responses: [[String: Any]] = []
        for c in calls {
            let name = c["name"] as? String ?? ""
            let args = c["args"] as? [String: Any] ?? [:]
            let id = c["id"] as? String ?? ""
            Trace.log("tool_call", ["name": name, "args": args])
            DispatchQueue.main.async { self.onTool?(name, args) }
            let started = Trace.now
            let r = await Tools.run(name, args)
            Trace.log(r.ok ? "tool_result" : "tool_error",
                      ["name": name, "result": r.text, "took_ms": Int(Trace.now - started), "image": r.jpeg != nil])
            var resp: [String: Any] = ["id": id, "name": name, "response": ["result": r.text]]
            if let jpg = r.jpeg {
                resp["parts"] = [["inlineData": ["mimeType": "image/jpeg", "data": jpg.base64EncodedString()]]]
            }
            responses.append(resp)
        }
        send(["toolResponse": ["functionResponses": responses]])
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        let why = reason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        Trace.log("live_closed", ["code": closeCode.rawValue, "reason": why])
        if state != .closed {
            set(.closed)
            if !why.isEmpty { DispatchQueue.main.async { self.onError?(why) } }
        }
    }
}
