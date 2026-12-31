import Foundation

/// Decides whether a sentence heard in hands-free was said to Dive, or to
/// somebody else in the room (or by a video that is playing). A small, fast
/// text model reads the words with what was asked just before.
enum Ears {
    /// Tried in order: each has its own free quota.
    static let models = ["gemini-3.1-flash-lite", "gemini-3.5-flash-lite"]

    /// Dev: how fast each small model answers this question.
    static func bench(key: String) async {
        var r = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=200")!)
        r.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        if let (d, _) = try? await URLSession.shared.data(for: r), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            Trace.log("models", ["names": ((o["models"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }.filter { $0.contains("flash") || $0.contains("lite") }])
        }
    }

    private static func ask(_ model: String, _ body: Data, _ key: String) async -> Bool? {
        var r = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent")!)
        r.httpMethod = "POST"
        r.timeoutInterval = 2.2
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        r.httpBody = body
        guard let (d, _) = try? await URLSession.shared.data(for: r),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        let parts = (((o["candidates"] as? [[String: Any]])?.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]]) ?? []
        let t = parts.compactMap { $0["text"] as? String }.joined()
        return (try? JSONSerialization.jsonObject(with: Data(t.utf8)) as? [String: Any])?["for_assistant"] as? Bool
    }

    /// No answer from the small models: the voice model itself wanted to act
    /// on the sentence, which is a good sign. Allow what is easy to undo;
    /// anything that writes or sends needs a plain command.
    static func fallback(_ text: String, calls: [String]) -> Bool {
        soundsLikeCommand(text) || easyToUndo(calls)
    }
    static func easyToUndo(_ calls: [String]) -> Bool {
        let safe: Set<String> = ["open_url", "open_app", "search", "look", "scroll", "media", "seek_video", "system", "read_page", "read_links", "window", "arrange_windows", "show_on_screen", "find_files", "switch_tab", "move_character"]
        return !calls.isEmpty && calls.allSatisfy(safe.contains)
    }

    /// A computer verb and a thing on the computer in the same sentence.
    static func soundsLikeCommand(_ text: String) -> Bool {
        let t = " " + text.lowercased() + " "
        let verbs = ["open", "khol", "search", "play", "pause", "scroll", "click", "like kar", "close", "band kar", "chala", "skip", "copy", "delete", "minimi", "dikha", "aage", "peeche", "forward", "dekhna hai", "dekhni hai", "dhoond", "highlight", "type", "laga", "chale jao", "pe jao",
                     "खोल", "सर्च", "प्ले", "पॉज", "स्क्रॉल", "क्लिक", "लाइक", "बंद कर", "चला", "स्किप", "कॉपी", "डिलीट", "दिखा", "हाईलाइट", "लगा", "चले जाओ"]
        let things = ["youtube", "video", "tab", "window", "screen", "page", "channel", "link", "chrome", "gmail", "whatsapp", "instagram", "google", "volume", "song", "gaana", "gaane", " ad ", "comment", "reel", "prime", "movie", "series", "news", "icon", "isko", "isse", "ye ", " it ", " it. ", " this ", " this. ", "file", "folder", "clip", "timeline", "button", "message", "neeche", "upar", "down", " up ",
                      "यूट्यूब", "वीडियो", "टैब", "विंडो", "स्क्रीन", "पेज", "चैनल", "लिंक", "व्हाट्सएप", "गाना", "गाने", "सॉन्ग", "ऐड", "इसको", "इसे", "यह", "नीचे", "ऊपर", "मैसेज"]
        return verbs.contains(where: t.contains) && things.contains(where: t.contains) && !t.contains("subscribe") && !t.contains("doston") && !t.contains("guys")
    }

    static func isForDive(_ text: String, names: [String], recent: [String], lastReply: String, key: String) async -> Bool? {
        let started = Date()
        let prompt = """
        A voice assistant called \(names.joined(separator: " / ")) controls the user's Mac (open sites, search, play, pause, like, click, scroll, send, delete, window control, answer questions). \
        Its microphone is always on, in a room where the user also talks to other people and videos play. The user speaks Hindi, English or Hinglish; the transcript can have spelling mistakes.
        What the user asked the assistant before (oldest first): \(recent.isEmpty ? "(nothing yet)" : recent.joined(separator: " | "))
        The assistant's last reply: \(lastReply.isEmpty ? "(none)" : lastReply)
        New sentence heard: "\(text)"
        Was this new sentence said TO the assistant?
        true: a command or question the assistant can act on ("ab is video ko kholo", "like karo", "neeche scroll karo", "YouTube pe jao"), a correction of what it just did, or a short answer to its reply. "Buddy", "bro" or "bhai" can mean the assistant when a computer command follows.
        false: talk with another person (names someone else, office or family talk, plans, feelings, food, a phone call), narration, lyrics or speech from a video, or a sentence fragment with no request. If you are not sure, answer false.
        """
        let body: [String: Any] = [
            "contents": [["role": "user", "parts": [["text": prompt]]]],
            "generationConfig": ["temperature": 0, "maxOutputTokens": 60, "thinkingConfig": ["thinkingLevel": "minimal"], "responseMimeType": "application/json",
                                 "responseSchema": ["type": "OBJECT", "properties": ["for_assistant": ["type": "BOOLEAN"]], "required": ["for_assistant"]]],
        ]
        // Both small models race (the second starts a little later): one of
        // them is often overloaded for seconds.
        let payload = try? JSONSerialization.data(withJSONObject: body)
        let won: (Bool, String)? = await withTaskGroup(of: (Bool, String)?.self) { g in
            for (i, m) in models.enumerated() {
                g.addTask {
                    if i > 0 { try? await Task.sleep(nanoseconds: 500_000_000) }
                    if Task.isCancelled { return nil }
                    guard let p = payload, let v = await ask(m, p, key) else { return nil }
                    return (v, m)
                }
            }
            for await r in g { if let r { g.cancelAll(); return r } }
            return nil
        }
        let answer = won?.0, used = won?.1 ?? "none", note = won == nil ? "no answer" : ""
        Trace.log("judge", ["text": text, "for_me": answer.map { $0 ? "yes" : "no" } ?? "unknown", "took_ms": Int(Date().timeIntervalSince(started) * 1000), "model": used, "note": note])
        return answer
    }
}

/// The user's own handles ("rajat.ships"), which speech recognition keeps
/// mishearing ("rajat.shubham", "rajat.chips").
enum Handles {
    private static let pattern = #"@?[A-Za-z][A-Za-z0-9]*(?:[._][A-Za-z0-9]+)+|@[A-Za-z0-9]+"#

    private static func matches(_ s: String, _ p: String) -> [Range<String.Index>] {
        guard let re = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]) else { return [] }
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range, in: s) }
    }
    private static func parts(_ h: String) -> [String] {
        h.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// The handle written after the site's name in the setting, else the first.
    static func own(site: String = "", accounts: String = Controller.myAccounts) -> String? {
        if !site.isEmpty, let r = accounts.range(of: site, options: .caseInsensitive) {
            let tail = String(accounts[r.upperBound...])
            if let m = matches(tail, pattern).first { return String(tail[m]).replacingOccurrences(of: "@", with: "") }
        }
        return matches(accounts, pattern).first.map { String(accounts[$0]).replacingOccurrences(of: "@", with: "") }
    }

    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var row = Array(0...b.count)
        for i in 0..<a.count {
            var prev = row[0]; row[0] = i + 1
            for j in 0..<b.count {
                let cost = min(row[j + 1] + 1, row[j] + 1, prev + (a[i] == b[j] ? 0 : 1))
                prev = row[j + 1]; row[j + 1] = cost
            }
        }
        return row[b.count]
    }

    /// Is `h` one of the user's handles, or a mishearing of one?
    static func isOwn(_ h: String, accounts: String = Controller.myAccounts) -> Bool {
        let p = parts(h)
        guard p.count >= 2 else { return false }
        // Said as a handle, a rough match is enough; "Rajat Sharma" is a person.
        let written = h.contains(".") || h.contains("_")
        return matches(accounts, pattern).contains { r in
            let o = parts(String(accounts[r]))
            guard o.count == p.count, o[0] == p[0] else { return false }
            return zip(o.dropFirst(), p.dropFirst()).allSatisfy { $0 == $1 || distance($0, $1) <= 2 || (written && $0.count > 3 && $1.count > 3 && $0.prefix(2) == $1.prefix(2)) }
        }
    }

    /// Only names said as a handle (with a dot or underscore) are corrected:
    /// "Rajat Sharma" stays Rajat Sharma.
    static func fix(_ s: String, site: String = "", accounts: String = Controller.myAccounts) -> String {
        guard !accounts.isEmpty else { return s }
        var out = s
        for r in matches(s, #"\b\w+ dot \w+\b"#).reversed() {
            let joined = s[r].replacingOccurrences(of: " dot ", with: ".", options: .caseInsensitive)
            if isOwn(joined, accounts: accounts) { out.replaceSubrange(r, with: joined) }
        }
        let base = out
        for r in matches(base, pattern).reversed() where isOwn(String(base[r]), accounts: accounts) {
            // Already right: leave it as it was said.
            if site.isEmpty, matches(accounts, pattern).contains(where: { parts(String(accounts[$0])) == parts(String(base[r])) }) { continue }
            let low = base.lowercased()
            let site = !site.isEmpty ? site : low.contains("youtu") ? "youtube" : "instagram"
            guard let mine = own(site: site, accounts: accounts) else { continue }
            out.replaceSubrange(r, with: (base[r].hasPrefix("@") ? "@" : "") + mine)
        }
        return out
    }

    /// Corrects a tool call's text before it runs. A search for the user's
    /// own handle goes straight to their page.
    static func fix(call name: String, _ args: [String: Any]) -> [String: Any] {
        guard ["open_url", "search", "copy_links", "read_page", "youtube_comment"].contains(name), !Controller.myAccounts.isEmpty else { return args }
        var a = args
        let all = args.values.compactMap { $0 as? String }.joined(separator: " ").lowercased()
        let site = all.contains("youtu") || name == "youtube_comment" ? "youtube" : all.contains("instagram") ? "instagram" : ""
        for k in ["url", "query", "channel"] {
            if let v = a[k] as? String { a[k] = fix(v, site: site) }
        }
        func page() -> String? {
            guard let h = own(site: site) else { return nil }
            return site == "youtube" ? "https://www.youtube.com/@\(h)/videos" : site == "instagram" ? "https://www.instagram.com/\(h)/" : nil
        }
        if name == "open_url", let u = a["url"] as? String, let c = URLComponents(string: u), c.path == "/results",
           let q = c.queryItems?.first(where: { $0.name == "search_query" })?.value?.replacingOccurrences(of: "+", with: " "),
           isOwn(q), let p = page() { a["url"] = p }
        if name == "search", let q = a["query"] as? String, isOwn(q), let p = page() { a["own_page"] = p }
        if (a as NSDictionary) != (args as NSDictionary) { Trace.log("handle_fixed", ["from": args, "to": a]) }
        return a
    }
}
