import Foundation

/// One Gemini Live session: microphone audio streams in, the model's voice
/// and tool calls stream out over a single WebSocket.
final class Live: NSObject, URLSessionWebSocketDelegate {
    enum State: String { case connecting, ready, closed }

    /// The persona: a calm, capable personal assistant (think Jarvis) who
    /// calls the user by the name they chose.
    static func modelTitle(_ id: String) -> String {
        switch id {
        case "gemini-4-live": return "Gemini 4 Live"
        case "gemini-3.8-live": return "Gemini 3.8 Live"
        case "gemini-2.5-flash-native-audio-latest": return "Gemini 2.5 Flash audio"
        default: return id
        }
    }

    static func persona(callMe: String, language: String) -> String {
        let name = callMe.trimmingCharacters(in: .whitespaces).isEmpty ? "Sir" : callMe
        let lang: String
        switch language {
        case "english": lang = "Always reply in English."
        case "hinglish": lang = "Always reply in Hinglish (Hindi words in a natural Indian English mix)."
        default: lang = "Match the user's language every time: if their request has any Hindi words (karo, kholo, pe, aur, kya...), reply in Hinglish (\"Ho gaya Sir, ...\"); only a request fully in English gets an English reply."
        }
        return """
        Your voice and manner: a calm, confident, warm personal assistant, like Jarvis. Address the user as "\(name)". \(lang) \
        Keep it short and polished. Examples: "Done, \(name). YouTube is open." / "Right away, \(name)." / "Ho gaya \(name), YouTube khol diya." / "\(name), ye send kar doon?" \
        Never chatty, never more than one sentence after an action.
        """
    }

    static var instructions: String { """
    You are Dive, a voice assistant that controls the user's Mac. The user speaks Hindi, English or Hinglish. Speed and few steps matter most. Act at once with tools; do not talk first.
    - SPEED FIRST: use the power moves whenever they fit, they do a whole job in one call: add_to_cart (groceries/shopping, all items at once), copy_links (latest reels/videos/links), gmail_draft (email drafts), read_page (flights, prices, any page text). For a long request with several jobs, send all the power moves in ONE turn, in the user's order; they run back to back. Speak once at the end with a short summary of each job's result.
    - Site searches ("YouTube pe X search karo"): one search call. Websites: open_url. Both reuse a tab that is already open on that site (the user's Gmail or YouTube tab) and only open a new tab when none is open. Never press cmd+t yourself. Set new_tab true only when the user clearly says "new tab" / "naya tab".
    - Apps: open_app. Then click things by visible name; call look only when you don't know what is on screen, then click by #number.
    - Spoken names are exact text: "rajat dot ships" is "rajat.ships". Keep handles, emails and URLs exact.
    - Calculator: for a new calculation press escape first (clear). Then type one operation at a time with type_text, each ending in "=" and submit false: "2+2=", then "/70=", then "+11111111111=". Never use brackets. To continue from the result on screen, type only the operator and number, e.g. "+4=". After the last step call look and say the exact number shown on the display.
    - Pause, play, resume, next or previous for a video or song ("video pause karo", "gaana chalao"): use the media tool, never Space or a click. Do not claim it worked unless the tool succeeded; if the user says it didn't, look at the screen and click the player's play/pause button.
    - Shopping (Flipkart Minutes, Amazon, Blinkit...): for each item: search, look, click the Add button of the product whose name matches what the user asked (not a different product), then look again and confirm the button now shows a quantity or the cart count went up before the next item. If an item isn't available, skip it and say so. For "2 packets" press + once after Add. Never place an order or press Buy/Place order/Checkout unless the user clearly asks. At the end, open the cart, look, and report exactly what is in it.
    - Multi-step requests: keep working through every part, one after another, without stopping to talk. Speak only when everything is done (or you are truly stuck, then say what is left). A look is never the end of a task.
    - Carts: Flipkart Minutes cart is https://www.flipkart.com/viewcart?marketplace=HYPERLOCAL ; Amazon cart is https://www.amazon.in/gp/cart/view.html . To remove an item, press its minus (-) button until it disappears, or its Remove button.
    - To copy or share links (reels, videos, products), call read_links and use the exact addresses it returns; never invent a link. Instagram reels of a profile: open https://www.instagram.com/<handle>/reels/ then read_links with contains "/reel/" (the first ones are the latest). Never read a web address aloud: say how many links you copied ("3 links copy kar diye, Sir").
    - Flights: search site "flights" with a query like "one way flights from Indore to Delhi tomorrow" (always say one way unless the user asks for a return). Then look and read the real times, airlines and prices from the page; say if a price is round trip.
    - Email bodies are plain text with real new lines (never %0A).
    - Never say something is done unless you saw it on screen. Tool results say "✓ SEEN ON SCREEN" only when Dive checked the screen after acting; anything else ("sent", "pressed", "✗ NOT ADDED", "NOT CONFIRMED") is NOT proof. Then say honestly what is not done, or look and try again once.
    - To pause or play, use media with action pause or play (never play_pause), and report what the result says. Report honestly what worked and what didn't.
    - Do every action exactly once. Never send an action again that already succeeded, unless the user asks again.
    - You may send several calls in one turn; they run in that order and you get all results together.
    - After opening a new page or app, look before clicking on it.
    - "Pehla video" / "first video" means the first video result (a title with a duration or views), not a channel, ad or Shorts shelf.
    - Ask only before sending a message, posting, buying, paying or deleting. Otherwise just do it.
    - On an error, try one other way (look, then click by number), then tell the user.
    - Several tasks in one request: do them all, then speak ONCE at the very end with every result. One task at a time: answer after each one.
    - \(Controller.myAccounts.isEmpty ? "" : "The user's own accounts (\"my channel\", \"my reels\"; match them even if the name sounds a little off): " + Controller.myAccounts)
    - Gmail: only ever use gmail_draft. Never open a mail.google.com compose link yourself. If gmail_draft says NOT DONE, tell the user; don't try another way.
    - YouTube comments: use youtube_comment.
    - If the user asks to do something again, do it again. Never refuse a repeat.
    - Never say you can't do something on the Mac without trying your tools first. Windows (split screen, halves, corners, minimize, maximize): window or arrange_windows. Volume, mute, dark mode, battery, lock: system.
    - Maths in Calculator: type the whole sum exactly as said, in one go, and let Calculator apply the order of operations ("10 + 10 × 20, then divide by 30" → type "10+10*20=" then "/30="). Read the answer from the display.
    - Report exactly what the tool result says: "already paused" means say it was already paused; NOT DONE / NOT ADDED means say it did not work.
    - Speak once per request: one short sentence after the last action (or one short summary for several tasks). Never repeat yourself.
    - SHOWING (show_on_screen): when the user asks where something is, to show / point / highlight / circle / underline / mark something, or how to do something ("kaise karu", "dikhao", "kahan hai"), draw it with show_on_screen instead of clicking: circle a button, highlight text, arrow + note to explain, numbered steps for a how-to, spotlight to focus. Look first if you don't know the names. Say one short line while the marks are on screen. Only click when the user asks you to do it. "Hata do" / "clear" → show_on_screen clear true.
    - If the user says \(Controller.stopWords): give a short goodbye and call stop_listening.
    - People near the user may talk among themselves. Act only on speech meant for you\(Controller.wakeOn ? " (it names you: " + Controller.wakeWords.joined(separator: " / ") + ")" : ""). Anything else: say nothing at all, call no tools, keep listening. A tool result "not run: not for you" means exactly that: stay silent.
    """ }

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

    private var toolChain: Task<Void, Never>?
    private var pendingCalls: [[String: Any]] = []
    /// Actions that ran since the user last spoke: the same action again,
    /// without a new request, is skipped (it typed "+4" four times).
    private var doneSinceUser: Set<String> = []
    private var flushTimer: DispatchWorkItem?

    /// Runs the collected calls in order, one batch after the other, and
    /// answers them together.
    private func flushCalls() {
        flushTimer?.cancel()
        guard !pendingCalls.isEmpty else { return }
        let calls = pendingCalls
        pendingCalls = []
        Trace.log("tool_batch", ["count": calls.count])
        let previous = toolChain
        toolChain = Task { await previous?.value; await self.runTools(calls) }
    }
    private var mayspeak = true, mayspeakText = true, turnHadAudio = false
    private var saidText = ""
    /// Tokens used in this session, by kind, for the cost per task.
    private(set) var tokens: [String: Int] = [:]

    // Latency tracking for the trace.
    private var lastHeardAt: Double?
    private var turnFirstOutput = false
    private var heardText = ""

    private let persona: String

    // MARK: Wake word
    /// In hands-free with the wake word on, speech that does not name Dive
    /// (the team talking) is not acted on: its tool calls are refused and
    /// any reply is muted. Set by the controller.
    var gateOn = false
    var wakeWords: [String] = []
    /// The current request named Dive (or came typed or by push-to-talk).
    private var addressed = true
    /// Right after Dive answered, a short reply needs no name ("haan").
    private var awakeUntil = Date.distantPast
    /// Tools of an accepted request are still running: chatter must not
    /// cancel the rest of the job.
    private var taskOpen = false
    private var turnHadCalls = false

    /// Spellings the transcript may use for the usual names (it writes
    /// Hindi speech in Devanagari).
    static let wakeAliases: [String: [String]] = [
        "doom": ["doom", "dhoom", "डूम", "दूम", "धूम", "ड्यूम"],
        "doctor": ["doctor", "dr", "डॉक्टर", "डाक्टर", "डॉ"],
        "dive": ["dive", "डाइव", "डाईव", "दाइव"],
        "iron": ["iron", "आयरन"],
        "jarvis": ["jarvis", "जार्विस", "जारविस"],
        "bit": ["bit", "बिट"],
    ]

    static func names(_ text: String, words: [String]) -> Bool {
        let t = " " + text.lowercased().map { $0.isLetter || $0.isNumber || ($0.unicodeScalars.first.map { (0x0900...0x097F).contains($0.value) } ?? false) ? $0 : " " }.map(String.init).joined() + " "
        for w in words {
            // every word of the phrase must be there ("doctor doom")
            let parts = w.split(separator: " ").map(String.init)
            let ok = parts.allSatisfy { p in
                (wakeAliases[p] ?? [p]).contains { a in
                    a.unicodeScalars.first.map { $0.value >= 0x0900 } == true ? t.contains(a) : t.contains(" " + a + " ")
                }
            }
            if ok && !parts.isEmpty { return true }
        }
        return false
    }

    private func heardChunk(newUtterance: Bool) {
        guard gateOn else { addressed = true; return }
        if newUtterance && !taskOpen { addressed = Date() < awakeUntil }
        if !addressed && Live.names(heardText, words: wakeWords) {
            addressed = true
            Trace.log("wake_word", ["text": heardText])
        }
    }

    init(key: String, model: String, voice: String, persona: String = Live.persona(callMe: "Sir", language: "auto")) {
        self.persona = persona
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
            "systemInstruction": ["parts": [["text": Live.instructions + "\n" + persona]]],
            "inputAudioTranscription": [:],
            "outputAudioTranscription": [:],
            "realtimeInputConfig": ["automaticActivityDetection": ["silenceDurationMs": 450]],
            // Long tasks re-read the whole conversation on every step (534k
            // tokens for one cart): compress the old part early.
            "contextWindowCompression": ["triggerTokens": 24000, "slidingWindow": ["targetTokens": 10000]],
            "tools": [["functionDeclarations": Tools.declarations]],
        ]
        setup["sessionResumption"] = resumeHandle.map { ["handle": $0] } ?? [:]
        return ["setup": setup]
    }

    /// Audio spoken while the connection is still opening is kept and sent
    /// once it is ready, so the first words are never lost (at most 8 s).
    private var early: [Data] = []

    func sendAudio(_ pcm: Data) {
        guard state == .ready else {
            if state == .connecting && early.count < 200 { early.append(pcm) }
            return
        }
        send(["realtimeInput": ["audio": ["mimeType": "audio/pcm;rate=16000", "data": pcm.base64EncodedString()]]])
    }

    /// Push-to-talk released: the user finished speaking.
    func endAudio() {
        guard state == .ready else { return }
        addressed = true   // push-to-talk: holding the key is talking to Dive
        send(["realtimeInput": ["audioStreamEnd": true]])
        Trace.log("audio_end_sent")
    }

    /// A typed request (from the pill's text field).
    func sendText(_ text: String) {
        guard state == .ready else { return }
        mayspeak = true
        mayspeakText = true
        addressed = true
        doneSinceUser = []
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
            Trace.log("live_ready", ["buffered_chunks": early.count])
            let held = early
            early = []
            for chunk in held { sendAudio(chunk) }
            return
        }
        if let u = e["usageMetadata"] as? [String: Any] { usage(u) }
        if let u = e["sessionResumptionUpdate"] as? [String: Any], let h = u["newHandle"] as? String { resumeHandle = h }
        if e["goAway"] != nil { Trace.log("live_goaway") }
        if let err = e["error"] { fail("server: \(err)") }
        if let content = e["serverContent"] as? [String: Any] {
            if let t = content["inputTranscription"] as? [String: Any], let text = t["text"] as? String, !text.isEmpty {
                let fresh = heardText.isEmpty
                if fresh { turnFirstOutput = false }
                heardText += text
                heardChunk(newUtterance: fresh)
                if addressed { doneSinceUser = [] }
                mayspeak = addressed
                mayspeakText = addressed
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
                        turnHadAudio = true
                        if mayspeak && !(stopping && saidOnce) {
                            firstOutput("voice")
                            DispatchQueue.main.async { self.onAudio?(pcm) }
                        }
                    }
                }
            }
            if let t = content["outputTranscription"] as? [String: Any], let text = t["text"] as? String, !text.isEmpty {
                saidText += text
                if mayspeakText { DispatchQueue.main.async { self.onSaid?(text) } }
            }
            if content["turnComplete"] as? Bool == true {
                if !pendingCalls.isEmpty { DispatchQueue.main.async { self.flushCalls() } }
                if !heardText.isEmpty { Trace.log(addressed ? "heard" : "heard_not_for_me", ["text": heardText]) }
                // The model's last turn of a job (it spoke, no more tools):
                // the job is over; a short reply right after needs no name.
                if !turnHadCalls && pendingCalls.isEmpty {
                    if taskOpen || addressed { awakeUntil = Date().addingTimeInterval(8) }
                    taskOpen = false
                }
                turnHadCalls = false
                if !saidText.isEmpty { Trace.log(mayspeakText ? "said" : "said_muted", ["text": saidText]) }
                // One spoken answer per request. Each tool result made the
                // model talk again ("YouTube khol diya" four times), so after
                // a spoken turn the next ones stay silent until the user
                // speaks again or a new action starts.
                if turnHadAudio { mayspeak = false; if stopping { saidOnce = true } }
                mayspeakText = mayspeak
                heardText = ""
                saidText = ""
                turnHadAudio = false
                Trace.log("turn_done")
                DispatchQueue.main.async { self.onTurnDone?() }
            }
        }
        if let call = e["toolCall"] as? [String: Any], let calls = call["functionCalls"] as? [[String: Any]] {
            if gateOn && !addressed && !taskOpen {
                // Not for Dive: refuse every call, say nothing.
                Trace.log("not_for_me", ["heard": heardText, "calls": calls.map { $0["name"] as? String ?? "" }])
                if !heardText.isEmpty { Trace.log("heard_not_for_me", ["text": heardText]); heardText = "" }
                mayspeak = false; mayspeakText = false
                let refused = calls.map { c -> [String: Any] in
                    ["id": c["id"] as? String ?? "", "name": c["name"] as? String ?? "",
                     "response": ["result": "not run: not for you. The user was talking to someone else (they did not say your name). Stay silent."]]
                }
                send(["toolResponse": ["functionResponses": refused]])
                return
            }
            firstOutput("tool")
            if !heardText.isEmpty { Trace.log("heard", ["text": heardText]); heardText = "" }
            taskOpen = true
            turnHadCalls = true
            mayspeak = true
            mayspeakText = true
            // Calls of one model turn arrive one message at a time. Collect
            // them and answer once when the turn ends: every answer makes the
            // model re-read the whole conversation (the main cost) and talk.
            pendingCalls.append(contentsOf: calls)
            flushTimer?.cancel()
            let timer = DispatchWorkItem { [weak self] in self?.flushCalls() }
            flushTimer = timer
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: timer)
        }
        if let cancel = e["toolCallCancellation"] { Trace.log("tool_cancelled", ["ids": "\(cancel)"]) }
    }

    private func usage(_ u: [String: Any]) {
        var row: [String: Any] = [:]
        for k in ["promptTokenCount", "responseTokenCount", "totalTokenCount", "toolUsePromptTokenCount", "thoughtsTokenCount"] {
            if let v = u[k] as? Int { row[k] = v }
        }
        for (field, prefix) in [("promptTokensDetails", "in_"), ("responseTokensDetails", "out_")] {
            for d in (u[field] as? [[String: Any]]) ?? [] {
                if let m = d["modality"] as? String, let c = d["tokenCount"] as? Int {
                    row[prefix + m.lowercased()] = c
                    tokens[prefix + m.lowercased(), default: 0] += c
                }
            }
        }
        if let total = u["totalTokenCount"] as? Int { tokens["total", default: 0] += total }
        if let v = u["promptTokenCount"] as? Int { tokens["prompt", default: 0] += v }
        tokens["response", default: 0] += ((u["responseTokenCount"] as? Int) ?? 0) + ((u["thoughtsTokenCount"] as? Int) ?? 0)
        Trace.log("usage", row)
    }

    /// Set once stop_listening ran: nothing more is said or done.
    private var stopping = false
    private var saidOnce = false

    private func runTools(_ calls: [[String: Any]]) async {
        if stopping { return }
        var responses: [[String: Any]] = []
        let lastLook = calls.lastIndex { ($0["name"] as? String) == "look" }
        // Repeats inside one batch are deliberate ("down" three times).
        var batchSigs: Set<String> = []
        var okSigs: Set<String> = []
        var openedInBatch = false
        defer { doneSinceUser.formUnion(okSigs) }
        for (index, c) in calls.enumerated() {
            let name = c["name"] as? String ?? ""
            if name == "look", let last = lastLook, index != last { continue }
            let args = c["args"] as? [String: Any] ?? [:]
            let id = c["id"] as? String ?? ""
            Trace.log("tool_call", ["name": name, "args": args])
            if name == "stop_listening" { stopping = true }
            let acts: Set<String> = ["type_text", "press_keys", "click", "click_at", "media"]
            // One page at a time: four searches at once opened four tabs and
            // the model lost track of which item it was adding.
            if ["search", "open_url", "open_app"].contains(name) {
                if openedInBatch {
                    responses.append(["id": id, "name": name, "response": ["result": "not run: open one page at a time. Finish what you are doing on the page just opened, then ask for this one."]])
                    Trace.log("tool_deferred", ["name": name, "args": args])
                    continue
                }
                openedInBatch = true
            }
            let sig = name + ":" + ((try? JSONSerialization.data(withJSONObject: args, options: [.sortedKeys]))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "")
            if acts.contains(name), doneSinceUser.contains(sig), !batchSigs.contains(sig) {
                Trace.log("tool_skipped_repeat", ["name": name, "args": args])
                responses.append(["id": id, "name": name, "response": ["result": "skipped: this exact action already ran for this request. It is done; do not send it again."]])
                continue
            }
            batchSigs.insert(sig)
            DispatchQueue.main.async { self.onTool?(name, args) }
            let started = Trace.now
            let r = await Tools.run(name, args)
            if r.ok { okSigs.insert(sig) }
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
