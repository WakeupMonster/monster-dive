import AppKit
import SwiftUI

/// What the voice model can do. Each tool is one fast, direct step.
enum Tools {
    static func obj(_ props: [String: [String: Any]], required: [String]) -> [String: Any] {
        ["type": "object", "properties": props, "required": required]
    }
    static let str: [String: Any] = ["type": "string"]

    static let filesArgs: [String: [String: Any]] = ["folder": str, "names": ["type": "array", "items": str], "kind": str, "newest": ["type": "integer"]]

    static let declarations: [[String: Any]] = [
        ["name": "open_app",
         "description": "Open or switch to a Mac app by name (Chrome, Notes, Settings, WhatsApp...). If no such app exists it opens the matching website.",
         "parametersJsonSchema": obj(["name": str], required: ["name"])],
        ["name": "open_url",
         "description": "Open a web address in the browser. Use for any website. If a tab is already open on that site, Dive switches to that tab and uses it (no new tab). new_tab true only when the user clearly says 'new tab'. Optional browser: Chrome, Safari, Arc, Brave.",
         "parametersJsonSchema": obj(["url": str, "browser": str, "new_tab": ["type": "boolean"]], required: ["url"])],
        ["name": "search",
         "description": "Search a site directly in one step: youtube, google, amazon, amazon fresh, flipkart, flipkart minutes, blinkit, zepto, flights (Google Flights, e.g. 'flights from Indore to Delhi tomorrow'), instagram, maps, wikipedia, github, reddit, x, linkedin, spotify, gmail, images, news, swiggy, zomato, primevideo (films and series on Amazon Prime / Prime Video; amazon is only the shop), hotstar, netflix. site \"here\" searches the page in front with its own box: use it for \"isi pe / yahan / is tab mein search karo\". Always use this instead of clicking a search box. If the site is already open in a tab, it searches there with the site's own search box (no new tab). new_tab true only when the user clearly says 'new tab'.",
         "parametersJsonSchema": obj(["site": str, "query": str, "browser": str, "new_tab": ["type": "boolean"]], required: ["site", "query"])],
        ["name": "look",
         "description": "See the screen: returns a numbered list of the front window's buttons, links and fields with positions on a 0-1000 grid. A screenshot comes along only when the list is thin or picture is true. Call it only when you need to find something on the screen.",
         "parametersJsonSchema": obj(["picture": ["type": "boolean"]], required: [])],
        ["name": "stop_listening",
         "description": "Turn the microphone off and end the session. Use when the user says to stop listening, be quiet, go to sleep, bye, 'bas', 'ruko', 'ab mat suno', or that they are talking to someone else.",
         "parametersJsonSchema": obj([:], required: [])],
        ["name": "click",
         "description": "Click a button, link, tab, menu or field in the front window, by its visible name (\"Subscribe\", \"Compose\") or by number from the last look (\"#12\"). hold: \"cmd\" or \"shift\" while clicking, to pick several things.",
         "parametersJsonSchema": obj(["target": str, "double": ["type": "boolean"], "hold": str], required: ["target"])],
        ["name": "click_at",
         "description": "Click a point on the screenshot from look, on a 0-1000 grid. Only when click by name cannot find it.",
         "parametersJsonSchema": obj(["x": ["type": "number"], "y": ["type": "number"], "double": ["type": "boolean"], "hold": str], required: ["x", "y"])],
        ["name": "type_text",
         "description": "Type text where the cursor is. Optional into: the name of a field to click first. submit true presses Return after.",
         "parametersJsonSchema": obj(["text": str, "into": str, "submit": ["type": "boolean"]], required: ["text"])],
        ["name": "press_keys",
         "description": "Press a key or shortcut, e.g. return, escape, cmd+t, cmd+w, cmd+l, space, down.",
         "parametersJsonSchema": obj(["keys": str], required: ["keys"])],
        ["name": "add_to_cart",
         "description": "Fast power move: adds several grocery or shopping items to the cart in one call (search, pick the matching product, press Add, + for quantity, check). Never orders or pays. store: flipkart minutes, flipkart, amazon, amazon fresh, blinkit, zepto. items: list of {name, qty}. qty is the number of packets (max 5): '12 eggs' is name '12 eggs' with qty 1; '2 packet milk' is qty 2.",
         "parametersJsonSchema": obj(["store": str, "items": ["type": "array", "items": obj(["name": str, "qty": ["type": "integer"]], required: ["name"])]], required: ["items"])],
        ["name": "copy_links",
         "description": "Fast power move: opens a page, waits for it, and copies the top N link addresses containing a filter to the clipboard. Only when the user asked to copy links. For a profile's newest reels: url https://www.instagram.com/<handle>/reels/ with contains /reel/.",
         "parametersJsonSchema": obj(["url": str, "contains": str, "count": ["type": "integer"]], required: ["url"])],
        ["name": "whatsapp_send",
         "description": "Sends one WhatsApp message in WhatsApp Web: opens the person's chat by name, checks it is the right chat, types, sends, and checks it shows. Only when the user asked to send it. contact: the name as the user said it; or \"pinned 1\" for the first pinned chat (\"pinned 2\" the second), \"top 1\" for the first chat in the list, \"open chat\" for the one that is open. also_called: another name for the same person, if the user gave one. text: the message; {clipboard} inserts the link or text copied last.",
         "parametersJsonSchema": obj(["contact": str, "also_called": str, "text": str], required: ["contact", "text"])],
        ["name": "whatsapp_delete",
         "description": "Deletes one message the user sent on WhatsApp, for everyone: the last one they sent in that chat, or the last one containing some words. Only when the user asked to delete it. contact: whose chat (empty = the chat that is open). for_everyone defaults to true.",
         "parametersJsonSchema": obj(["contact": str, "also_called": str, "containing": str, "for_everyone": ["type": "boolean"]], required: [])],
        ["name": "gmail_draft",
         "description": "Fast power move: opens Gmail, presses Compose and types to, subject and body like a person; Gmail saves it as a draft. Never sent. Write {clipboard} in the body to insert what copy_links just copied (use it when both run in the same turn).",
         "parametersJsonSchema": obj(["to": str, "subject": str, "body": str, "new_tab": ["type": "boolean"]], required: ["to", "body"])],
        ["name": "window",
         "description": "Move, size or minimize a window (the front app's, or app's). action: minimize, restore, minimize_all, full, left_half, right_half, top_half, bottom_half, top_left, top_right, bottom_left, bottom_right, left_third, middle_third, right_third, center. Use for split screen, half screen, corners, minimize, maximize.",
         "parametersJsonSchema": obj(["action": str, "app": str], required: ["action"])],
        ["name": "arrange_windows",
         "description": "Put up to 4 apps on screen at once, one per slot (e.g. the four corners, or left/right halves). Opens apps that are not open, opens a new window when the same app is listed twice or new_window is true, and opens a Chrome profile by name (profile). One call for the whole layout.",
         "parametersJsonSchema": obj(["windows": ["type": "array", "items": obj(["app": str, "slot": str, "profile": str, "new_window": ["type": "boolean"]], required: ["app", "slot"])]], required: ["windows"])],
        ["name": "system",
         "description": "Mac settings: volume and brightness (value 0-100 to set, or by to change from now, e.g. 20 or -20), mute, unmute, dark_mode, light_mode, toggle_dark_mode, battery (read), usage (read: what uses the processor and memory), lock_screen.",
         "parametersJsonSchema": obj(["action": str, "value": ["type": "integer"], "by": ["type": "integer"]], required: ["action"])],
        ["name": "youtube_comment",
         "description": "Fast power move: opens a YouTube channel's Nth latest video (index 1 = newest; Shorts if the channel has no long videos) and posts the comment, then checks it shows. Only when the user asked for that exact comment. channel: a handle like @Rajat_Ships, or the channel name.",
         "parametersJsonSchema": obj(["channel": str, "index": ["type": "integer"], "text": str], required: ["channel", "text"])],
        ["name": "read_page",
         "description": "Fast power move: opens a URL (optional) and returns the page's visible text in reading order, to read prices, times or results without a screenshot. For flights use https://www.google.com/travel/flights?q=one%20way%20flights%20from%20Indore%20to%20Delhi%20tomorrow",
         "parametersJsonSchema": obj(["url": str], required: [])],
        ["name": "read_links",
         "description": "Get the real web addresses of the links visible on the page, top to bottom, and copy them to the clipboard. Optional contains filters them, e.g. \"/reel/\" for Instagram reels, \"/watch\" for YouTube videos. Use it to copy or share links.",
         "parametersJsonSchema": obj(["contains": str], required: [])],
        ["name": "media",
         "description": "Control what is playing (YouTube in any browser, Spotify, Music...) like the keyboard's media keys, whatever window has focus: pause, play, play_pause, next, previous, mute, volume_up, volume_down. Always use this to pause, play or skip a video or song. Use pause / play (not play_pause) when the user says which: Dive then watches the screen and reports whether the video really stopped or started.",
         "parametersJsonSchema": obj(["action": ["type": "string", "enum": ["pause", "play", "play_pause", "next", "previous", "mute", "volume_up", "volume_down"]]], required: ["action"])],
        ["name": "seek_video",
         "description": "Jump inside the video on screen: 'aage badhao', '15 minute forward', '50 seconds skip', 'peeche karo', '10 minute pe le jao'. by_seconds: forward (positive) or back (negative) from now. to_seconds: a time from the start. Reports the time the player shows afterwards. The only way to do this; never click around for it.",
         "parametersJsonSchema": obj(["by_seconds": ["type": "number"], "to_seconds": ["type": "number"]], required: [])],
        ["name": "show_on_screen",
         "description": "Draw on the user's screen to SHOW them something (like a teacher's marker on glass; clicks pass through). Use when the user asks to show, point, highlight, circle, mark, underline, 'kahan hai', 'dikhao', 'batao kaise', or to guide them step by step without clicking. marks: list of {kind, target, text, color}. kind: circle (pen circle), highlight (yellow highlighter over text), underline, box, arrow (curved arrow with a note), note (a note card beside it), step (numbered step badges 1,2,3 for a how-to), spotlight (dims everything else), point (Dive's cursor bobbing on it). target: a button/link name, '#n' from look, or ANY text visible on screen (prices, words in images and PDFs work). Or give x,y (and w,h) on the 0-1000 grid of look's screenshot. text: a short label (max ~8 words). caption: one sentence shown at the bottom of the screen. seconds: how long (default 12; 0 = until cleared). add true keeps earlier marks. clear true removes all marks ('hata do', 'clear').",
         "parametersJsonSchema": obj([
            "marks": ["type": "array", "items": obj(["kind": ["type": "string", "enum": Annotations.Kind.allCases.map(\.rawValue)], "target": str, "text": str, "color": str,
                                                     "x": ["type": "number"], "y": ["type": "number"], "w": ["type": "number"], "h": ["type": "number"]], required: ["kind"])],
            "caption": str, "seconds": ["type": "number"], "add": ["type": "boolean"], "clear": ["type": "boolean"]], required: [])],
        ["name": "find_files",
         "description": "Lists files in one of the user's folders. folder: as the user said it (Downloads, 'Boom Plus Bold', Downloads/Doom + Board, a full path), 'finder' for the folder open in Finder, 'selection' for what is selected in Finder. kind: video, image, audio, folder, or an ending like pdf. names: only these. newest: only the N newest.",
         "parametersJsonSchema": obj(filesArgs, required: ["folder"])],
        ["name": "open_files",
         "description": "Opens a folder in Finder, or files in their app. app: a certain app (e.g. VN, Photoshop). Same folder, names, kind, newest as find_files. Only folder given: opens that folder in Finder.",
         "parametersJsonSchema": obj(filesArgs.merging(["app": str]) { a, _ in a }, required: ["folder"])],
        ["name": "drag_files",
         "description": "Drags real files from a folder and drops them on an app, like dragging out of Finder: onto a video editor's timeline, an upload box, a chat, a mail. Reports whether the app took them. Same folder, names, kind, newest as find_files. app: the app to drop on (brought to the front). Where: x and y on the 0-1000 grid of the screenshot (best), or target, a name or #number on screen; empty = the middle of the window. Originals are copied, never moved.",
         "parametersJsonSchema": obj(filesArgs.merging(["app": str, "target": str, "x": ["type": "number"], "y": ["type": "number"]]) { a, _ in a }, required: ["folder"])],
        ["name": "drag",
         "description": "Drags something that is on the screen from one place to another (a clip on a timeline, a slider, a card, a window edge). Points are on the 0-1000 grid of the screenshot; from_target / to_target are names or #numbers and can replace them. For files from a folder use drag_files.",
         "parametersJsonSchema": obj(["from_x": ["type": "number"], "from_y": ["type": "number"], "to_x": ["type": "number"], "to_y": ["type": "number"], "from_target": str, "to_target": str], required: [])],
        ["name": "cut_video",
         "description": "Edits raw video clips: removes the silences and the repeated or broken takes, joins the clips in name order and saves a NEW video beside them (originals untouched). Same folder, names, kind, newest as find_files. separate true: one cut file per clip instead of one joined video. remove_retakes false: only silences. pause_seconds: how long a silence must be to go (default 0.5; smaller is tighter). trim_only true with from_seconds / to_seconds: only trims. app: also open the result in this editor.",
         "parametersJsonSchema": obj(filesArgs.merging(["separate": ["type": "boolean"], "remove_retakes": ["type": "boolean"], "pause_seconds": ["type": "number"], "trim_only": ["type": "boolean"], "from_seconds": ["type": "number"], "to_seconds": ["type": "number"], "app": str]) { a, _ in a }, required: ["folder"])],
        ["name": "switch_tab",
         "description": "Goes to a browser tab that is already open. name: words from its title or site ('Google Meet', 'Gmail', 'Claude'). Or number: its place in the front window (9 = ninth, -1 = last).",
         "parametersJsonSchema": obj(["name": str, "number": ["type": "integer"]], required: [])],
        ["name": "move_character",
         "description": "Moves Dive's own character on the screen: top, bottom, left, right, center, top left, top right, bottom left, bottom right.",
         "parametersJsonSchema": obj(["position": str], required: ["position"])],
        ["name": "scroll",
         "description": "Scroll the front window. direction up or down, amount in screens (default 1).",
         "parametersJsonSchema": obj(["direction": str, "amount": ["type": "number"]], required: ["direction"])],
    ]

    struct Result {
        var text: String
        var jpeg: Data? = nil
        var ok: Bool { !text.hasPrefix("error") }
    }

    /// When the last page or app was opened, so `look` waits for it to load.
    static var lastNavigation = Date.distantPast

    static func run(_ name: String, _ a: [String: Any]) async -> Result {
        if ["open_app", "open_url", "search", "gmail_draft", "youtube_comment", "whatsapp_send", "whatsapp_delete"].contains(name) { lastNavigation = Date() }
        func s(_ k: String) -> String { (a[k] as? String) ?? (a[k].map { "\($0)" } ?? "") }
        func b(_ k: String) -> Bool { (a[k] as? Bool) ?? false }
        func n(_ k: String) -> Double? { (a[k] as? Double) ?? (a[k] as? Int).map(Double.init) }
        // An open tab on the site is reused unless the user asked for a new one.
        Apps.wantNewTab = b("new_tab")
        defer { Apps.wantNewTab = false }
        let needsAX: Set<String> = ["click", "click_at", "type_text", "press_keys", "scroll", "look", "add_to_cart", "copy_links", "read_page", "youtube_comment", "gmail_draft", "whatsapp_send", "whatsapp_delete", "window", "arrange_windows", "show_on_screen", "seek_video", "drag_files", "drag"]
        if needsAX.contains(name) && !AX.trusted {
            return Result(text: "error: Monster Dive needs Accessibility permission (System Settings > Privacy & Security > Accessibility). Tell the user.")
        }
        switch name {
        case "open_app":
            return Result(text: await Apps.open(s("name")))
        case "open_url":
            return Result(text: await Apps.openURL(s("url"), browser: s("browser")))
        case "search":
            return Result(text: await Apps.search(site: s("site"), query: s("query"), browser: s("browser"), ownPage: s("own_page")))
        case "look":
            return await look(picture: b("picture"))
        case "stop_listening":
            return Result(text: "ok, the microphone turns off after your goodbye")
        case "click":
            if let f = Input.modifiers[s("hold").lowercased()] {
                return await MainActorHop.run {
                    guard let it = item(s("target")) else { return Result(text: "error: nothing called \"\(s("target"))\" in the front window") }
                    AX.show(it.center, it.label); Input.click(it.center, with: f)
                    return Result(text: "clicked \"\(it.label)\" holding \(s("hold"))")
                }
            }
            return await MainActorHop.run { click(s("target"), double: b("double")) }
        case "click_at":
            guard let x = n("x"), let y = n("y") else { return Result(text: "error: x and y needed") }
            let r = Screen.bounds
            let p = CGPoint(x: r.minX + x / 1000 * r.width, y: r.minY + y / 1000 * r.height)
            AX.show(p, "")
            Input.click(p, double: b("double"), with: Input.modifiers[s("hold").lowercased()] ?? [])
            return Result(text: "clicked at \(Int(x)),\(Int(y))")
        case "type_text":
            if !s("into").isEmpty {
                let r = click(s("into"), double: false)
                if !r.ok { return r }
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
            Input.type(s("text"))
            // Text that already ends in "=" has been worked out: a Return
            // would be a second "=", which repeats the last operation in
            // Calculator (it added the last number twice).
            let submit = b("submit") && !s("text").hasSuffix("=")
            if submit { usleep(40_000); _ = Input.press("return") }
            return Result(text: "typed \(s("text").count) characters" + (submit ? " and pressed return" : ""))
        case "add_to_cart":
            let raw = (a["items"] as? [[String: Any]]) ?? []
            let items = raw.compactMap { d -> (String, Int)? in
                guard let n = d["name"] as? String, !n.isEmpty else { return nil }
                return (n, max(1, (d["qty"] as? Int) ?? Int((d["qty"] as? Double) ?? 1)))
            }
            guard !items.isEmpty else { return Result(text: "error: no items") }
            return Result(text: await Macros.addToCart(store: s("store").isEmpty ? "flipkart minutes" : s("store"), items: items))
        case "copy_links":
            return Result(text: await Macros.copyLinks(url: s("url"), contains: s("contains"), count: Int(n("count") ?? 3)))
        case "window":
            return Result(text: await WindowTools.place(app: s("app"), action: s("action").lowercased()))
        case "arrange_windows":
            let raw = (a["windows"] as? [[String: Any]]) ?? []
            let items = raw.prefix(6).map { d in
                (app: (d["app"] as? String) ?? "", slot: ((d["slot"] as? String) ?? "full").lowercased(),
                 profile: d["profile"] as? String, newWindow: (d["new_window"] as? Bool) ?? false)
            }.filter { !$0.app.isEmpty }
            return Result(text: await WindowTools.arrange(items))
        case "system":
            return Result(text: SystemTools.act(s("action").lowercased(), value: n("value").map { Int($0) }, by: n("by").map { Int($0) }))
        case "youtube_comment":
            return Result(text: await Macros.youtubeComment(channel: s("channel"), index: Int(n("index") ?? 1), text: s("text")))
        case "whatsapp_send":
            return Result(text: await WhatsApp.send(to: [s("contact"), s("also_called")], text: s("text"), dry: b("dry")))
        case "whatsapp_delete":
            return Result(text: await WhatsApp.deleteLast(in: [s("contact"), s("also_called")], containing: s("containing"),
                                                          everyone: (a["for_everyone"] as? Bool) ?? true, dry: b("dry")))
        case "gmail_draft":
            return Result(text: await Macros.gmailDraft(to: s("to"), subject: s("subject"), body: s("body")))
        case "read_page":
            return Result(text: await Macros.readPage(url: s("url")))
        case "read_links":
            // Just opened the page: wait until its links stop changing.
            var ls: [(String, String)] = []
            let stop = Date().addingTimeInterval(max(0.6, 4 - Date().timeIntervalSince(lastNavigation)))
            var previous = -1
            repeat {
                ls = await MainActorHop.run { AX.links(containing: s("contains")) }
                if !ls.isEmpty && ls.count == previous { break }
                previous = ls.count
                try? await Task.sleep(nanoseconds: 350_000_000)
            } while Date() < stop
            if !ls.isEmpty {
                let text = ls.prefix(30).map(\.1).joined(separator: "\n")
                await MainActorHop.run {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
            }
            if ls.isEmpty { return Result(text: "no matching links visible; scroll or open the right page first") }
            return Result(text: "Copied to the clipboard:\n" + ls.prefix(30).enumerated().map { "\($0.offset + 1). \($0.element.1)  (\($0.element.0.prefix(50)))" }.joined(separator: "\n"))
        case "media":
            let act = s("action")
            if act == "pause" || act == "play" { return Result(text: await Motion.mediaVerified(play: act == "play")) }
            if let err = Input.media(act) { return Result(text: "error: \(err)") }
            return Result(text: "sent \(act) to what is playing")
        case "seek_video":
            guard n("by_seconds") != nil || n("to_seconds") != nil else { return Result(text: "error: by_seconds or to_seconds needed") }
            return Result(text: await Seek.run(by: n("by_seconds"), to: n("to_seconds")))
        case "find_files":
            return Result(text: await Files.list(Files.Ask(a)))
        case "open_files":
            return Result(text: await Files.open(Files.Ask(a), app: s("app")))
        case "drag_files":
            return Result(text: await FileDrag.run(Files.Ask(a), to: s("target"), app: s("app"), x: n("x"), y: n("y")))
        case "drag":
            let g = Screen.bounds
            func place(_ t: String, _ x: Double?, _ y: Double?) async -> CGPoint? {
                if let x, let y { return CGPoint(x: g.minX + x / 1000 * g.width, y: g.minY + y / 1000 * g.height) }
                return t.isEmpty ? nil : await MainActorHop.run { item(t)?.center }
            }
            guard let p = await place(s("from_target"), n("from_x"), n("from_y")), let q = await place(s("to_target"), n("to_x"), n("to_y")) else {
                return Result(text: "✗ NOT DONE: could not find the start or the end of the drag. Look with picture true and give all four numbers.")
            }
            AX.show(p, "")
            await MainActorHop.run { Input.letThrough(p); Input.letThrough(q) }
            await Input.dragPath(from: p, to: q)
            await MainActorHop.run { Input.restoreThrough() }
            return Result(text: "dragged. Look to see whether it moved before you say so.")
        case "cut_video":
            return Result(text: await Cut.run(Files.Ask(a), a))
        case "switch_tab":
            let r = await MainActorHop.run { BrowserTabs.go(name: s("name"), number: n("number").map { Int($0) }) }
            lastNavigation = Date()
            return Result(text: r)
        case "move_character":
            return Result(text: await MainActor.run { AppDelegate.shared?.moveCharacter(s("position")) ?? "error: no character" })
        case "press_keys":
            if let err = Input.press(s("keys")) { return Result(text: "error: \(err)") }
            return Result(text: "pressed \(s("keys"))")
        case "show_on_screen":
            return Result(text: await annotate(a))
        case "scroll":
            let screens = n("amount") ?? 1
            let lines = Int(screens * 15) * (s("direction").lowercased().hasPrefix("u") ? -1 : 1)
            Input.scroll(lines: lines)
            return Result(text: "scrolled \(s("direction"))")
        default:
            return Result(text: "error: unknown tool \(name)")
        }
    }

    static func annotate(_ a: [String: Any]) async -> String {
        if (a["clear"] as? Bool) == true {
            await MainActorHop.run { MainActor.assumeIsolated { Annotations.shared.clear() } }
            return "✓ cleared the marks"
        }
        let raw = (a["marks"] as? [[String: Any]]) ?? []
        let r = Screen.bounds
        var items: [(Annotations.Kind, CGRect, String, Color)] = []
        var missing: [String] = []
        for d in raw.prefix(8) {
            let kind = Annotations.Kind(rawValue: ((d["kind"] as? String) ?? "circle").lowercased()) ?? .circle
            let target = (d["target"] as? String) ?? ""
            let text = (d["text"] as? String) ?? ""
            func num(_ k: String) -> Double? { (d[k] as? Double) ?? (d[k] as? Int).map(Double.init) }
            var rect: CGRect?
            if let x = num("x"), let y = num("y") {
                let w = num("w") ?? 50, h = num("h") ?? 40
                // x,y is the centre unless a size came with it
                let gx = num("w") == nil ? x - w / 2 : x, gy = num("h") == nil ? y - h / 2 : y
                rect = CGRect(x: r.minX + gx / 1000 * r.width, y: r.minY + gy / 1000 * r.height, width: w / 1000 * r.width, height: h / 1000 * r.height)
            } else if !target.isEmpty {
                rect = await Annotations.locate(target)
            }
            guard let rect else { missing.append(target.isEmpty ? kind.rawValue : target); continue }
            items.append((kind, rect, text, Annotations.color((d["color"] as? String) ?? "", for: kind)))
        }
        let caption = (a["caption"] as? String) ?? ""
        let secs = (a["seconds"] as? Double) ?? (a["seconds"] as? Int).map(Double.init) ?? 12
        let add = (a["add"] as? Bool) ?? false
        if items.isEmpty && caption.isEmpty {
            return "✗ NOT SHOWN: could not find \(missing.joined(separator: ", ")) on the screen. Call look, then mark by #number or x,y."
        }
        let shown = items
        await MainActorHop.run { MainActor.assumeIsolated { Annotations.shared.show(shown, caption: caption, seconds: secs, add: add) } }
        Trace.log("annotate", ["marks": items.map { "\($0.0.rawValue)@\(Int($0.1.minX)),\(Int($0.1.minY)) \($0.2)" }, "missing": missing])
        var out = "✓ drawn on screen: " + items.map { "\($0.0.rawValue)" + ($0.2.isEmpty ? "" : " \"\($0.2)\"") }.joined(separator: ", ")
        if !caption.isEmpty { out += "; caption shown" }
        if !missing.isEmpty { out += ". Not found on screen: \(missing.joined(separator: ", "))" }
        return out + (secs > 0 ? " (fades in \(Int(secs)) s)" : " (stays until cleared)")
    }

    /// The thing on screen with this name, or #number from the last look.
    static func item(_ target: String) -> AX.Item? {
        let t = target.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("#"), let i = Int(t.dropFirst()) { return AX.lastItems.indices.contains(i) ? AX.lastItems[i] : nil }
        return AX.find(t, in: AX.items())
    }

    static func click(_ target: String, double: Bool) -> Result {
        let t = target.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("#"), let i = Int(t.dropFirst()), i >= 0, i < AX.lastItems.count {
            let it = AX.lastItems[i]
            if double { AX.show(it.center, it.label); Input.click(it.center, double: true); return Result(text: "double-clicked \"\(it.label)\"") }
            return Result(text: AX.activate(it))
        }
        let items = AX.items()
        guard let it = AX.find(t, in: items) else {
            AX.lastItems = items
            let names = items.prefix(40).map { "\"\($0.label)\"" }.filter { $0 != "\"\"" }.joined(separator: ", ")
            return Result(text: "error: nothing called \"\(t)\" in the front window. Visible: \(names). Call look to see the screen.")
        }
        if double { AX.show(it.center, it.label); Input.click(it.center, double: true); return Result(text: "double-clicked \"\(it.label)\"") }
        return Result(text: AX.activate(it))
    }

    static func look(picture: Bool) async -> Result {
        // Just opened something: wait until the window stops changing.
        // Web pages: until their content count holds (0.8-3.5 s).
        // Native apps: their accessibility list is ready almost at once.
        let since = Date().timeIntervalSince(lastNavigation)
        var items: [AX.Item] = []
        if since < 3.5 {
            if since < 0.5 { try? await Task.sleep(nanoseconds: UInt64((0.5 - since) * 1e9)) }
            var previous = -1
            let stop = lastNavigation.addingTimeInterval(3.5)
            while Date() < stop {
                items = await MainActorHop.run { AX.items() }
                // In a browser only the page counts: Chrome's own buttons are
                // there long before the page has loaded.
                let browser = AX.frontIsBrowser
                let count = browser ? items.filter(\.inPage).count : items.count
                if count > 3 && count == previous && (!browser || Date().timeIntervalSince(lastNavigation) > 0.8) { break }
                previous = count
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            Trace.log("look_waited", ["ms": Int(Date().timeIntervalSince(lastNavigation) * 1000), "items": items.count,
                                      "page_items": items.filter(\.inPage).count])
        } else {
            items = await MainActorHop.run { AX.items() }
        }
        AX.lastItems = items
        let app = NSWorkspace.shared.frontmostApplication?.localizedName ?? "unknown"
        // A screenshot costs far more than the list. Send one only when the
        // list is thin (images, canvases, video) or the model asked for it.
        let named = items.filter { !$0.label.isEmpty }.count
        let sendPicture = picture || named < 12
        let text = "Front app: \(app). Elements (number, kind, name, position on 0-1000 grid). Page content comes first; browser- items are the browser's own tabs and buttons."
            + (sendPicture ? "" : " No screenshot attached: call look with picture true if you need to see images or layout.")
            + "\n" + (items.isEmpty ? "(no accessible elements; use the screenshot)" : AX.describe(items, screen: Screen.bounds))
        return Result(text: text, jpeg: sendPicture ? await Screen.jpeg(maxWidth: 1024, quality: 0.5) : nil)
    }
}

/// Accessibility calls are safest on one thread.
enum MainActorHop {
    static func run<T>(_ body: @escaping () -> T) async -> T {
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume(returning: body()) } }
    }
}
