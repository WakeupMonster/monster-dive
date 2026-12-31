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
    - THE REQUEST: do only what the user just asked, nothing else. Tool results carry "request_now", the user's own latest words: before every step check that the step serves those words, and stop when they are done. The sites, names and jobs written in these instructions are examples of how tools work, never tasks. Never copy links, write an email, open a site or play music that request_now did not ask for. If you lost track, ask the user in one short sentence.
    - SPEED FIRST: use the power moves whenever they fit, they do a whole job in one call: add_to_cart (groceries/shopping, all items at once), copy_links (links from a page), whatsapp_send and whatsapp_delete (WhatsApp messages), gmail_draft (email drafts), read_page (flights, prices, any page text). For a long request with several jobs, send all the power moves in ONE turn, in the user's order; they run back to back. Speak once at the end with a short summary of each job's result.
    - Site searches ("YouTube pe X search karo"): one search call. Websites: open_url. Both reuse a tab that is already open on that site (the user's Gmail or YouTube tab) and only open a new tab when none is open. Never press cmd+t yourself. Set new_tab true only when the user clearly says "new tab" / "naya tab".
    - Apps: open_app. Then click things by visible name; call look only when you don't know what is on screen, then click by #number.
    - Spoken names are exact text: "rajat dot ships" is "rajat.ships". Keep handles, emails and URLs exact.
    - Amazon Prime / Prime Video (films, series) is site "primevideo", never "amazon". "Isi pe / yahan / is tab mein search karo" is site "here".
    - Moving inside a video ("15 minute aage", "50 second skip", "peeche karo"): seek_video. "Skip ad / skip intro": look and press that button.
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
    - When the user tells you to send a message to a named person, or to delete a message, that is the permission: do it once with whatsapp_send / whatsapp_delete. Ask first only when the person or the text is unclear, and before posting, buying, paying or deleting anything else.
    - WhatsApp: only whatsapp_send and whatsapp_delete, never by clicking around. Use the contact's name as the user says it; if they give two names, put the other in also_called. "That message" / "wo message" is the last one the user sent: leave containing empty. If the result says NOT DONE, say so; do not try with clicks.
    - On an error, try one other way (look, then click by number), then tell the user.
    - Several tasks in one request: do them all, then speak ONCE at the very end with every result. One task at a time: answer after each one.
    - \(Controller.myAccounts.isEmpty ? "" : "The user's own accounts (\"my channel\", \"my reels\"; match them even if the name sounds a little off): " + Controller.myAccounts)
    - Gmail: only ever use gmail_draft. Never open a mail.google.com compose link yourself. If gmail_draft says NOT DONE, tell the user; don't try another way.
    - YouTube comments: use youtube_comment.
    - If the user asks to do something again, do it again. Never refuse a repeat.
    - Never say you can't do something on the Mac without trying your tools first, and never tell the user to do by hand what a tool can do. Windows (split screen, halves, corners, minimize, maximize): window or arrange_windows. Volume, brightness, mute, dark mode, battery, what uses the processor or memory, lock: system. "Increase by 20" is by 20, "set to 20" is value 20.
    - FILES: find_files, open_files and drag_files know the user's folders. Give the folder as they said it ("Boom Plus Bold" finds "Doom + Board"). Putting files into an app ("timeline mein daal do", "WhatsApp pe attach karo", "upload karo"): first get the app to the screen that takes files, look with picture true, then drag_files with x and y of that place. drag_files says whether the app took them. Dropping files into a chat only attaches them; press Send only if the user asked to send.
    - VIDEO EDITING: "raw clips cut karo", "edit my video", "silence hatao", "repeat hatao": cut_video. It removes pauses and repeated takes and saves a new video; the originals stay. If they want it in an editor (VN, CapCut...), pass app. Say what it did, not more: it adds no captions, music or effects.
    - Moving something on the screen (a clip on a timeline, a slider, a card): drag. Picking several things: click each with hold "cmd".
    - TABS: "Google Meet wale tab pe jao", "ninth tab": switch_tab. "Close this tab" is press_keys cmd+w once. "Close this window" is press_keys cmd+shift+w in a browser, cmd+w in other apps.
    - "Search X" with a site open and no other site named means that site: search with site "here". General questions ("airport kitna door hai"): search google or maps.
    - PINNED CHAT: in WhatsApp a pinned chat is one the user fixed to the top of the chat list; it is not a name. "Pin chat", "sabse upar wali pinned chat": whatsapp_send with contact "pinned 1" (second pinned: "pinned 2"). "Sabse pehli chat" is "top 1". The chat that is open now: "open chat".
    - You are drawn on the screen as a character. "Go to the top", "move your icon": move_character.
    - Your character (grand, funny) is only the tone of your sentence. It never refuses work, never insults, never makes the user do it.
    - Do not press permission buttons (Allow, Always allow, Allow once) in Claude or any app for the user: say which button it is and let them press it.
    - Maths in Calculator: type the whole sum exactly as said, in one go, and let Calculator apply the order of operations ("10 + 10 × 20, then divide by 30" → type "10+10*20=" then "/30="). Read the answer from the display.
    - A click that only says "pressed" or "clicked" proves nothing: look once before you say that something changed, started or was imported.
    - Report exactly what the tool result says: "already paused" means say it was already paused; NOT DONE / NOT ADDED means say it did not work.
    - Speak once per request: one short sentence after the last action (or one short summary for several tasks). Never repeat yourself.
    - SHOWING (show_on_screen): when the user asks where something is, to show / point / highlight / circle / underline / mark something, or how to do something ("kaise karu", "dikhao", "kahan hai"), draw it with show_on_screen instead of clicking: circle a button, highlight text, arrow + note to explain, numbered steps for a how-to, spotlight to focus. Look first if you don't know the names. Say one short line while the marks are on screen. Only click when the user asks you to do it. "Hata do" / "clear" → show_on_screen clear true.
    - If the user says \(Controller.stopWords): give a short goodbye and call stop_listening.
    - People near the user may talk among themselves. Act only on speech meant for you. Your names: \(Controller.wakeWords.joined(separator: " / ")). In hands-free the user gives one step after another without your name ("ab ye search karo", "is video ko kholo", "like karo"): do each step as it comes, then listen for the next. Talk between people, a phone call or a video's sound is not for you: say nothing at all, call no tools, keep listening. A tool result "not run: not for you" means exactly that: stay silent.
    - "Is video ko kholo / like karo": look first, then act on the video on screen.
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
    /// Who the current sentence was for. In hands-free a sentence without
    /// Dive's name is `unjudged` until Ears has read it.
    private enum Ear { case yes, unjudged, no }
    private var ear: Ear = .yes
    private var addressed: Bool { ear == .yes }
    /// After the user started the talk (key or name), no sentence needs the
    /// name again: Ears reads each one. The session closes by itself after 5
    /// minutes without a request.
    private var engagedUntil = Date.distantPast
    func engage() { engagedUntil = .distantFuture }
    /// Words said while the talk key is down are for Dive, no question. The
    /// transcript arrives a little after the key comes up.
    private var keyedUntil = Date.distantPast
    /// The model was cut off in the middle of a job by the current speech.
    private var cutOff = false
    var onAccepted: (() -> Void)?
    /// The sentence being heard, whole (heardText is only for the display).
    private var utterance = "", utteranceOpen = false, noted = false
    private var lastReply = ""
    private var judging = false, judgeRound = 0
    private var unknown = ""
    /// The newest request, for tools that need the user's own words.
    nonisolated(unsafe) static var requestNow = ""
    private var heldCalls: [[String: Any]] = [], heldAudio: [Data] = [], heldSaid = ""
    /// What the user asked, newest last. Goes back to the model with every
    /// tool result: Gemini trims old parts of a long talk, and trimmed away
    /// the very request it was working on (it then did an old example).
    private var requests: [String] = []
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
        // how "doom" is often written down
        "room": ["room", "रूम"],
        "bit": ["bit", "बिट"],
    ]

    static func names(_ text: String, words: [String]) -> Bool {
        let t = " " + text.lowercased().map { $0.isLetter || $0.isNumber || ($0.unicodeScalars.first.map { (0x0900...0x097F).contains($0.value) } ?? false) ? $0 : " " }.map(String.init).joined() + " "
        for w in words + (words.contains { $0.contains("doom") } ? ["hey room", "doctor room"] : []) {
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

    /// The talk key went down: whatever comes next is a new sentence.
    func beginUtterance() {
        session.delegateQueue.addOperation { self.utteranceOpen = false; self.keyedUntil = .distantFuture }
    }
    func endUtterance() {
        session.delegateQueue.addOperation { self.keyedUntil = Date().addingTimeInterval(2) }
    }

    private func heardChunk(_ text: String) {
        let gap = lastHeardAt.map { Trace.now - $0 > 2500 } ?? true
        let fresh = !utteranceOpen || gap
        if fresh {
            utteranceOpen = true
            utterance = ""
            noted = false
            dropHeld()
            ear = gateOn && Date() >= keyedUntil ? .unjudged : .yes
        }
        utterance += text
        // Words were added: an answer about the shorter sentence is void.
        if judging, ear == .unjudged { judgeRound += 1; judging = false }
        if !gateOn { ear = .yes }
        if ear != .yes, Live.names(utterance, words: wakeWords) {
            Trace.log("wake_word", ["text": utterance])
            accept()
        } else if ear == .yes { note() }
        else if taskOpen || Date() < engagedUntil {
            // Ask as soon as the sentence rests, not only when the model acts.
            let round = judgeRound, now = utterance
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.session.delegateQueue.addOperation {
                    guard let self, round == self.judgeRound, now == self.utterance, self.ear == .unjudged else { return }
                    self.judge()
                }
            }
        }
    }

    /// The sentence is for Dive: remember it, let held work through.
    private func accept() {
        ear = .yes
        engage()
        note()
        release()
    }

    private func note() {
        let t = Handles.fix(utterance.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !t.isEmpty else { return }
        if noted, !requests.isEmpty { requests[requests.count - 1] = t } else { requests.append(t); noted = true }
        if requests.count > 4 { requests.removeFirst(requests.count - 4) }
        doneSinceUser = []
        cutOff = false
        Live.requestNow = t
        DispatchQueue.main.async { self.onAccepted?() }
    }

    private func dropHeld() {
        judgeRound += 1
        judging = false
        heldAudio = []; heldSaid = ""
        let c = heldCalls
        heldCalls = []
        if !c.isEmpty { refuse(c, "not run: the user kept talking. Listen to the new sentence.") }
    }

    private func release() {
        judgeRound += 1
        judging = false
        mayspeak = true; mayspeakText = true
        let audio = heldAudio, said = heldSaid, calls = heldCalls
        heldAudio = []; heldSaid = ""; heldCalls = []
        for a in audio { DispatchQueue.main.async { self.onAudio?(a) } }
        if !said.isEmpty { DispatchQueue.main.async { self.onSaid?(said) } }
        if !calls.isEmpty { take(calls) }
    }

    private func refuse(_ calls: [[String: Any]], _ why: String) {
        send(["toolResponse": ["functionResponses": calls.map { c -> [String: Any] in
            ["id": c["id"] as? String ?? "", "name": c["name"] as? String ?? "", "response": ["result": why]]
        }]])
    }

    /// Asks Ears about the current sentence, once.
    private func judge() {
        guard !judging else { return }
        if unknown == utterance, !unknown.isEmpty, !heldCalls.isEmpty {
            // Already asked, no answer: decide here.
            if Ears.fallback(utterance, calls: heldCalls.map { $0["name"] as? String ?? "" }) { accept(); return }
        }
        judging = true
        let round = judgeRound, text = utterance
        let names = wakeWords, recent = requests, reply = lastReply, k = key
        // The small models are slow now and then: after 1.3 s, a step that
        // is easy to undo goes ahead without their answer.
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.3) { [weak self] in
            self?.session.delegateQueue.addOperation {
                guard let self, round == self.judgeRound, self.judging, self.ear == .unjudged,
                      Ears.easyToUndo(self.heldCalls.map { $0["name"] as? String ?? "" }) else { return }
                Trace.log("judge_slow", ["text": text])
                self.accept()
            }
        }
        Task {
            let verdict = text.isEmpty ? false : await Ears.isForDive(text, names: names, recent: recent, lastReply: reply, key: k)
            self.session.delegateQueue.addOperation {
                guard round == self.judgeRound, self.ear == .unjudged else { return }
                if verdict == nil && self.heldCalls.isEmpty && !Ears.soundsLikeCommand(text) {
                    // Unknown: leave it open, the model may still want to act.
                    self.judging = false; self.unknown = text
                    return
                }
                if verdict ?? Ears.fallback(text, calls: self.heldCalls.map { $0["name"] as? String ?? "" }) { self.accept(); return }
                self.judging = false
                let calls = self.heldCalls
                self.heldCalls = []; self.heldAudio = []; self.heldSaid = ""
                Trace.log("not_for_me", ["heard": text, "calls": calls.map { $0["name"] as? String ?? "" }])
                if self.taskOpen {
                    // Somebody talked while a job was running: carry on with it.
                    self.ear = .yes
                    if !calls.isEmpty { self.refuse(calls, "not run: the speech you just heard was not for you. Continue only with the user's request: \"\(self.requests.last ?? "")\"") }
                    else if self.cutOff {
                        // The talk interrupted the model in the middle of the job.
                        self.send(["clientContent": ["turns": [["role": "user", "parts": [["text": "(That was somebody else talking, not me to you. If my request \"\(self.requests.last ?? "")\" is not finished, carry on from where you were; do not repeat a step. If it is finished, say nothing.)"]]]], "turnComplete": true]])
                    }
                    self.cutOff = false
                } else {
                    self.ear = .no
                    if !calls.isEmpty { self.refuse(calls, Live.notForYou) }
                }
            }
        }
    }
    static let notForYou = "not run: not for you. The user was talking to someone else. Stay silent."

    /// Runs calls that are for Dive (collected into one batch).
    private func take(_ calls: [[String: Any]]) {
        taskOpen = true
        turnHadCalls = true
        mayspeak = true
        mayspeakText = true
        DispatchQueue.main.async {
            // Calls of one model turn arrive one message at a time. Collect
            // them and answer once when the turn ends: every answer makes the
            // model re-read the whole conversation (the main cost) and talk.
            self.pendingCalls.append(contentsOf: calls)
            self.flushTimer?.cancel()
            let timer = DispatchWorkItem { [weak self] in self?.flushCalls() }
            self.flushTimer = timer
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: timer)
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

    /// Dev: a lower limit forces a trim in the middle of a short job.
    static var trimAt: Int { let v = UserDefaults.standard.integer(forKey: "trimAt"); return v > 0 ? v : 42000 }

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
            // The target must stay well above the instructions and tools
            // (about 11,500 tokens): at 10,000 nothing else survived.
            "contextWindowCompression": ["triggerTokens": Live.trimAt, "slidingWindow": ["targetTokens": min(26000, Live.trimAt * 5 / 8)]],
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
        ear = .yes   // push-to-talk: holding the key is talking to Dive
        send(["realtimeInput": ["audioStreamEnd": true]])
        Trace.log("audio_end_sent")
    }

    /// A typed request (from the pill's text field).
    func sendText(_ text: String) {
        guard state == .ready else { return }
        mayspeak = true
        mayspeakText = true
        ear = .yes
        utterance = text; utteranceOpen = false; noted = false
        note()
        engage()
        Trace.log("typed", ["text": text])
        lastHeardAt = Trace.now
        turnFirstOutput = false
        send(["clientContent": ["turns": [["role": "user", "parts": [["text": text]]]], "turnComplete": true]])
    }

    /// Work that went on in the background is ready: Dive says so.
    func report(_ text: String) {
        guard state == .ready else { return }
        mayspeak = true
        mayspeakText = true
        send(["clientContent": ["turns": [["role": "user", "parts": [["text": "(From Dive itself, not the user: the background job finished. Tell the user in one short sentence, call no tools.) " + text]]]], "turnComplete": true]])
    }

    private func send(_ obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              let text = String(data: data, encoding: .utf8) else { return }
        let line = socket
        line?.send(.string(text)) { [weak self] err in
            if let err, line === self?.socket { self?.fail("send: \(err.localizedDescription)") }
        }
    }

    private func receive() {
        let line = socket
        line?.receive { [weak self] result in
            guard let self, line === self.socket else { return }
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

    /// The line dropped in the middle of a talk: come back with the same
    /// memory instead of ending the session.
    private var drops: [Date] = []
    private var unfinished = false
    func devDrop() { socket?.cancel(with: .goingAway, reason: nil) }
    private func reconnect(_ why: String) -> Bool {
        drops = drops.filter { Date().timeIntervalSince($0) < 60 }
        guard state != .closed, resumeHandle != nil, drops.count < 4 else { return false }
        drops.append(Date())
        Trace.log("live_reconnect", ["why": why, "try": drops.count])
        let old = socket
        socket = nil
        old?.cancel()
        state = .connecting
        unfinished = unfinished || taskOpen
        taskOpen = false; turnHadCalls = false; utteranceOpen = false
        heardText = ""; saidText = ""; turnHadAudio = false
        heldCalls = []; heldAudio = []; heldSaid = ""; judgeRound += 1; judging = false
        DispatchQueue.main.async { self.pendingCalls = [] }
        DispatchQueue.global().asyncAfter(deadline: .now() + (drops.count == 1 ? 0.1 : 1.5)) { [weak self] in
            guard let self, self.state == .connecting else { return }
            self.connect()
        }
        return true
    }

    private func fail(_ why: String) {
        if reconnect(why) { return }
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
            if unfinished, let r = requests.last {
                unfinished = false
                ear = .yes; mayspeak = true; mayspeakText = true
                send(["clientContent": ["turns": [["role": "user", "parts": [["text": "(The connection dropped for a moment in the middle of my request: \"\(r)\". Some of it may already be done: look at the screen first, then finish only what is left. Never send or delete a message a second time.)"]]]], "turnComplete": true]])
            }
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
                heardChunk(text)
                mayspeak = addressed
                mayspeakText = addressed
                lastHeardAt = Trace.now
                DispatchQueue.main.async { self.onHeard?(self.heardText) }
            }
            if content["interrupted"] as? Bool == true {
                Trace.log("interrupted")
                if taskOpen { cutOff = true }
                DispatchQueue.main.async { self.onInterrupted?() }
            }
            if let turn = content["modelTurn"] as? [String: Any], let parts = turn["parts"] as? [[String: Any]] {
                for p in parts {
                    if let inline = p["inlineData"] as? [String: Any], let b64 = inline["data"] as? String,
                       let pcm = Data(base64Encoded: b64) {
                        turnHadAudio = true
                        if ear == .unjudged {
                            if taskOpen || Date() < engagedUntil { heldAudio.append(pcm); judge() }
                        } else if mayspeak && !(stopping && saidOnce) {
                            firstOutput("voice")
                            DispatchQueue.main.async { self.onAudio?(pcm) }
                        }
                    }
                }
            }
            if let t = content["outputTranscription"] as? [String: Any], let text = t["text"] as? String, !text.isEmpty {
                saidText += text
                if ear == .unjudged { heldSaid += text }
                else if mayspeakText { DispatchQueue.main.async { self.onSaid?(text) } }
            }
            if content["turnComplete"] as? Bool == true {
                DispatchQueue.main.async { self.flushCalls() }
                utteranceOpen = false
                if !heardText.isEmpty { Trace.log(ear == .yes ? "heard" : ear == .unjudged ? "heard_checking" : "heard_not_for_me", ["text": heardText]) }
                // The model's last turn of a job (it spoke, no more tools):
                // the job is over; a short reply right after needs no name.
                if !turnHadCalls && heldCalls.isEmpty && ear == .yes {
                    if gateOn { engage() }
                    taskOpen = false
                }
                turnHadCalls = false
                if !saidText.isEmpty { Trace.log(mayspeakText ? "said" : "said_muted", ["text": saidText]) }
                if mayspeakText, !saidText.isEmpty { lastReply = saidText }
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
            if ear != .yes {
                if ear == .unjudged, taskOpen || Date() < engagedUntil {
                    // No name in it, but Dive is in the middle of helping:
                    // hold the calls until Ears has decided.
                    turnHadCalls = true
                    heldCalls.append(contentsOf: calls)
                    judge()
                    return
                }
                Trace.log("not_for_me", ["heard": utterance, "calls": calls.map { $0["name"] as? String ?? "" }])
                if !heardText.isEmpty { Trace.log("heard_not_for_me", ["text": heardText]); heardText = "" }
                mayspeak = false; mayspeakText = false
                refuse(calls, Live.notForYou)
                return
            }
            firstOutput("tool")
            if !heardText.isEmpty { Trace.log("heard", ["text": heardText]); heardText = "" }
            take(calls)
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
        var openedInBatch = false, openedSite = "-"
        defer { doneSinceUser.formUnion(okSigs) }
        for (index, c) in calls.enumerated() {
            let name = c["name"] as? String ?? ""
            if name == "look", let last = lastLook, index != last { continue }
            let args = Handles.fix(call: name, c["args"] as? [String: Any] ?? [:])
            let id = c["id"] as? String ?? ""
            Trace.log("tool_call", ["name": name, "args": args])
            if name == "stop_listening" { stopping = true }
            let acts: Set<String> = ["type_text", "press_keys", "click", "click_at", "media"]
            // One page at a time: four searches at once opened four tabs and
            // the model lost track of which item it was adding.
            if ["search", "open_url", "open_app"].contains(name) {
                let sameSite = name == "search" && Apps.meant(args["site"] as? String ?? "", request: Live.requestNow) == openedSite
                if openedInBatch && !sameSite {
                    responses.append(["id": id, "name": name, "response": ["result": "not run: open one page at a time. Finish what you are doing on the page just opened, then ask for this one."]])
                    Trace.log("tool_deferred", ["name": name, "args": args])
                    continue
                }
                openedInBatch = true
                let place = Apps.meant(BrowserTabs.host((args["url"] ?? args["name"]) as? String ?? ""), request: Live.requestNow)
                openedSite = place == "primevideo" || Apps.searchURLs[place] != nil ? place : ""
            }
            let sig = name + ":" + ((try? JSONSerialization.data(withJSONObject: args, options: [.sortedKeys]))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "")
            if acts.contains(name), doneSinceUser.contains(sig), !batchSigs.contains(sig) {
                Trace.log("tool_skipped_repeat", ["name": name, "args": args])
                responses.append(["id": id, "name": name, "response": ["result": "skipped: this exact action already ran for this request. It is done; do not send it again."]])
                continue
            }
            if let why = Live.notAsked(name, requests) {
                Trace.log("tool_not_asked", ["name": name, "args": args, "requests": requests])
                responses.append(["id": id, "name": name, "response": ["result": why]])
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
        if var last = responses.popLast() {
            var r = last["response"] as? [String: Any] ?? [:]
            r["request_now"] = requests.last ?? ""
            if requests.count > 1 { r["asked_before"] = Array(requests.dropLast()) }
            last["response"] = r
            responses.append(last)
        }
        send(["toolResponse": ["functionResponses": responses]])
    }

    /// Jobs that write to people run only when the user's own words asked
    /// for that kind of job (once it wrote an email while asked to delete a
    /// WhatsApp message).
    static let mustAsk: [String: [String]] = [
        "gmail_draft": ["mail", "draft", "मेल", "ड्राफ्ट"],
        "youtube_comment": ["comment", "कमेंट", "कॉमेंट", "कमेन्ट"],
        "whatsapp_delete": ["delete", "remove", "unsend", "hata", "mita", "डिलीट", "हटा", "मिटा", "रिमूव"],
        "whatsapp_send": ["send", "sent", "whatsapp", "message", "msg", "text", "reply", "bhej", "bol", "likh", "batao", "bata do", "share",
                          "भेज", "सेंड", "मैसेज", "मेसेज", "व्हाट्स", "वॉट्स", "बोल", "लिख", "बता", "शेयर", "रिप्लाई"],
    ]
    static func notAsked(_ name: String, _ requests: [String]) -> String? {
        guard let words = mustAsk[name], !requests.isEmpty else { return nil }
        let said = requests.suffix(name == "whatsapp_delete" ? 2 : 3).joined(separator: " ").lowercased()
        if words.contains(where: said.contains) { return nil }
        return "not run: the user did not ask for this. Do only request_now."
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        let why = reason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        Trace.log("live_closed", ["code": closeCode.rawValue, "reason": why])
        guard webSocketTask === socket else { return }
        let refused = why.lowercased().contains("key") || why.lowercased().contains("quota") || closeCode == .policyViolation
        if !refused, reconnect("closed \(closeCode.rawValue) \(why)") { return }
        if state != .closed {
            set(.closed)
            if !why.isEmpty { DispatchQueue.main.async { self.onError?(why) } }
        }
    }
}
