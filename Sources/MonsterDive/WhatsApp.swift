import AppKit

/// Whole WhatsApp Web jobs in one call. Every step is checked on screen, and
/// nothing is typed until the open chat really is the person asked for.
enum WhatsApp {
    typealias Item = AX.Item
    static func read(_ budget: Double = 1.2) async -> [Item] {
        await MainActorHop.run { AX.items(limit: 600, budget: budget) }.filter(\.inPage)
    }
    /// The whole chat, or nil when it could not be read completely.
    static func readWhole() async -> [Item]? {
        for _ in 0..<4 {
            let r = await MainActorHop.run { (AX.items(limit: 3000, budget: 4, cap: 3000), AX.readAll) }
            if r.1 { return r.0.filter(\.inPage) }
        }
        return nil
    }
    static func tokens(_ s: String) -> [String] { AX.norm(s).split(separator: " ").map(String.init) }

    /// "Type a message to Smoll 🙋🏻‍♀️🌻": the box says whose chat is open.
    static func composer(_ items: [Item]) -> Item? {
        items.filter { $0.isField && AX.norm($0.label).hasPrefix("type a message") }.max { $0.frame.minY < $1.frame.minY }
    }
    static func openName(_ items: [Item]) -> String {
        guard let c = composer(items) else { return "" }
        for p in ["Type a message to group ", "Type a message to "] where c.label.hasPrefix(p) { return String(c.label.dropFirst(p.count)) }
        if let h = items.first(where: { $0.label.hasPrefix("Contact info ") }) { return String(h.label.dropFirst(13)) }
        return ""
    }
    /// Every word asked for, in order, at the start of the chat's name.
    static func same(_ name: String, _ asked: String) -> Bool {
        let a = tokens(asked), n = tokens(name)
        return !a.isEmpty && n.count >= a.count && Array(n.prefix(a.count)) == a
    }

    static func wait(_ seconds: Double, _ ok: ([Item]) -> Bool) async -> [Item] {
        let stop = Date().addingTimeInterval(seconds)
        var items: [Item] = []
        repeat {
            items = await read()
            if ok(items) { return items }
            try? await Task.sleep(nanoseconds: 200_000_000)
        } while Date() < stop
        return items
    }

    /// Opens the chat. Returns the name on it, or why it could not.
    static func openChat(_ names: [String]) async -> (name: String, problem: String?) {
        let asked = names.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !tokens($0).isEmpty }
        if !Macros.onSite("whatsapp") {
            _ = await Apps.openURL("https://web.whatsapp.com", browser: nil, sameSiteIsEnough: true)
        }
        func search(_ i: [Item]) -> Item? {
            i.first { $0.isField && AX.norm($0.label).hasPrefix("search") }
                ?? i.filter { $0.isField && !AX.norm($0.label).hasPrefix("type a message") }.min { $0.frame.minX < $1.frame.minX }
        }
        let items = await wait(12) { search($0) != nil || composer($0) != nil }
        guard Macros.onSite("whatsapp") else { return ("", "WhatsApp Web is not in front") }
        let open = openName(items)
        if asked.isEmpty { return open.isEmpty ? ("", "no chat is open") : (open, nil) }
        if asked.contains(where: { same(open, $0) }) { return (open, nil) }
        guard let box = search(items) else { return ("", "WhatsApp Web did not show its search box (not signed in, or still loading)") }
        for name in asked {
            await MainActorHop.run { AX.show(box.center, "search"); Input.click(box.center) }
            usleep(150_000)
            _ = Input.press("cmd+a"); usleep(40_000)
            Input.type(name)
            try? await Task.sleep(nanoseconds: 900_000_000)
            // rows: "2 unread messages Smoll 🌻 4:16 pm last message"
            func title(_ row: String) -> String {
                var t = row.replacingOccurrences(of: #"^\d+ unread messages?\s*"#, with: "", options: .regularExpression)
                if let r = t.range(of: #"\s(\d{1,2}:\d{2}\s?([ap]m)?|Yesterday|Today|(Mon|Tues|Wednes|Thurs|Fri|Satur|Sun)day|\d{1,2}/\d{1,2}/\d{2,4})(\s|$)"#, options: [.regularExpression, .caseInsensitive]) { t = String(t[..<r.lowerBound]) }
                return t
            }
            let found = await wait(3) { $0.contains { $0.role == "AXRow" && same(title($0.label), name) } }
            var rows: [(Item, String)] = []
            for r in found where r.role == "AXRow" && !r.label.contains("is also in this group") {
                let t = title(r.label)
                if same(t, name), !rows.contains(where: { tokens($0.1) == tokens(t) }) { rows.append((r, t)) }
            }
            if rows.isEmpty { continue }
            let exact = rows.filter { tokens($0.1) == tokens(name) }
            guard let pick = exact.count == 1 ? exact.first : rows.count == 1 ? rows.first : nil else {
                return ("", "more than one chat matches \"\(name)\": \(rows.prefix(5).map(\.1).joined(separator: ", ")). Ask the user which one")
            }
            await MainActorHop.run { AX.show(pick.0.center, pick.1); Input.click(pick.0.center) }
            let now = await wait(4) { same(openName($0), name) }
            if same(openName(now), name) {
                // Leave the chat list as it was, without the search.
                if let x = now.first(where: { $0.role == "AXButton" && abs($0.center.y - box.center.y) < 14 && $0.center.x > box.center.x && $0.center.x < box.frame.maxX + 60 }) { await MainActorHop.run { Input.click(x.center) } }
                return (openName(now), nil)
            }
            return ("", "pressed \(pick.1) but its chat did not open")
        }
        return ("", "no WhatsApp chat called \(asked.joined(separator: " or ")). Ask the user for the name saved in WhatsApp")
    }

    static func value(_ it: Item) -> String {
        let v = AX.string(it.element, kAXValueAttribute).replacingOccurrences(of: "\u{200B}", with: "")
        return AX.norm(v).hasPrefix("type a message") ? "" : v
    }

    static func send(to names: [String], text raw: String, dry: Bool) async -> String {
        let clip = await MainActorHop.run { NSPasteboard.general.string(forType: .string) ?? "" }
        let text = raw.replacingOccurrences(of: "{clipboard}", with: clip).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !names.allSatisfy({ tokens($0).isEmpty }) else { return "✗ NOT DONE: whose chat? Ask the user." }
        guard !text.isEmpty else { return "✗ NOT DONE: there is no text to send (the clipboard is empty). Nothing was sent." }
        let chat = await openChat(names)
        if let p = chat.problem { return "✗ NOT DONE: \(p). Nothing was sent." }
        guard let box = composer(await read()) else { return "✗ NOT DONE: no message box in the chat with \(chat.name). Nothing was sent." }
        let draft = await MainActorHop.run { value(box) }
        if !draft.isEmpty { return "✗ NOT DONE: the chat with \(chat.name) already has unsent text in the box (\"\(draft.prefix(80))\"). Ask the user what to do with it. Nothing was sent." }
        await MainActorHop.run { AX.show(box.center, chat.name); Input.click(box.center) }
        usleep(180_000)
        for (n, line) in text.components(separatedBy: "\n").enumerated() {
            if n > 0 { _ = Input.press("shift+return"); usleep(40_000) }
            if !line.isEmpty { Input.type(line) }
        }
        usleep(250_000)
        // The right chat, and the whole text in it, before Return.
        let key = AX.norm(text)
        let ready = await wait(2) { i in composer(i).map { AX.norm(value($0)) == key } ?? false }
        guard let full = composer(ready), names.contains(where: { same(openName(ready), $0) }) else {
            return "✗ NOT DONE: the chat changed while typing. Nothing was sent."
        }
        let typed = await MainActorHop.run { value(full) }
        guard AX.norm(typed) == key else { return "✗ NOT DONE: the message box shows \"\(typed.prefix(80))\" instead of the message. Nothing was sent." }
        if dry { return "dry run: typed in the chat with \(chat.name), not sent" }
        _ = Input.press("return")
        let after = await wait(4) { i in composer(i).map { value($0).isEmpty } ?? false }
        let emptied = composer(after).map { value($0).isEmpty } ?? false
        let first = String(AX.norm(text.components(separatedBy: "\n")[0]).prefix(40))
        let shows = after.contains { !$0.isField && $0.center.x > (composer(after)?.frame.minX ?? 0) && AX.norm($0.label).contains(first) }
        if emptied && shows { return "✓ SEEN ON SCREEN: the message to \(chat.name) is sent: \"\(text.prefix(120))\"" }
        return "✗ NOT CONFIRMED: pressed send in the chat with \(chat.name) but the message does not show yet. Do not send it again; look first."
    }

    // MARK: - Delete

    /// The user's own messages carry a time with ticks: "4:15 pm Read".
    static func mine(_ items: [Item]) -> [Item] {
        let left = composer(items)?.frame.minX ?? 0
        return items.filter {
            $0.center.x > left && $0.role != "AXRow"
                && $0.label.range(of: #"^\s*\d{1,2}:\d{2}\s?([ap]m)?\s+(Read|Delivered|Sent|Pending)\s*$"#, options: [.regularExpression, .caseInsensitive]) != nil
        }.sorted { $0.frame.minY < $1.frame.minY }
    }

    static func hover(_ p: CGPoint) {
        Input.letThrough(p)
        for d in [CGFloat(-14), -5, 0] {
            let q = CGPoint(x: p.x + d, y: p.y)
            CGWarpMouseCursorPosition(q)
            CGAssociateMouseAndMouseCursorPosition(1)
            CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: .mouseMoved, mouseCursorPosition: q, mouseButton: .left)?.post(tap: .cghidEventTap)
            usleep(25_000)
        }
    }

    static func deleteLast(in names: [String], containing: String, everyone: Bool, dry: Bool) async -> String {
        let chat = await openChat(names)
        if let p = chat.problem { return "✗ NOT DONE: \(p). Nothing was deleted." }
        let home = CGEvent(source: nil)?.location
        defer {
            if let h = home { CGWarpMouseCursorPosition(h); CGAssociateMouseAndMouseCursorPosition(1) }
            Input.restoreThrough()
        }
        let want = AX.norm(containing)
        var tick: Item?, items: [Item] = []
        var before: Item?
        // Newest message first: go to the end of the chat.
        try? await Task.sleep(nanoseconds: 500_000_000)
        if let down = (await read()).first(where: { AX.norm($0.label).contains("scroll to bottom") }) {
            await MainActorHop.run { Input.click(down.center) }
            try? await Task.sleep(nanoseconds: 700_000_000)
        }
        for _ in 0..<5 {
            // A half-read chat once made an older message look like the last.
            guard let whole = await readWhole() else { return "✗ NOT DONE: could not read the whole chat with \(chat.name). Nothing was deleted." }
            items = whole
            let ticks = mine(items)
            if want.isEmpty { tick = ticks.last } else {
                // the tick just under the last matching text
                let left = composer(items)?.frame.minX ?? 0
                if let t = items.filter({ $0.center.x > left && !$0.isField && $0.role != "AXRow" && AX.norm($0.label).contains(want) }).max(by: { $0.frame.maxY < $1.frame.maxY }) {
                    tick = ticks.first { $0.center.y >= t.center.y - 6 && $0.center.y - t.frame.maxY < 60 }
                }
            }
            if let t = tick { before = ticks.last { $0.center.y < t.center.y - 4 }; break }
            if let c = composer(items) { await MainActorHop.run { Input.scroll(lines: -9, at: CGPoint(x: c.center.x, y: c.frame.minY - 250)) } }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        guard let tick else { return "✗ NOT DONE: found no message from the user\(want.isEmpty ? "" : " with \"\(containing)\"") in the chat with \(chat.name). Nothing was deleted." }
        // What the message says, for the answer.
        let left = composer(items)?.frame.minX ?? 0
        let above = items.filter { !$0.isField && ["AXStaticText", "AXLink"].contains($0.role) && $0.center.x > left && $0.center.y <= tick.center.y + 2 && tick.center.y - $0.center.y < 60 && $0.label != tick.label && $0.label.count > 2 }
        let what = above.map(\.label).joined(separator: " ").prefix(100)

        func has(_ i: [Item], _ names: [String]) -> Item? {
            for n in names { if let x = i.first(where: { AX.norm($0.label) == n && $0.role != "AXStaticText" }) ?? i.first(where: { AX.norm($0.label) == n }) { return x } }
            return nil
        }
        func press(_ it: Item) async { await MainActorHop.run { AX.show(it.center, it.label); Input.click(it.center) } }
        // The menu button exists only while the mouse is over the message.
        let options = ["open message options", "message options", "context menu"]
        var arrow: Item?
        for dx in [CGFloat(0), -40, -90] {
            await MainActorHop.run { hover(CGPoint(x: tick.center.x + dx, y: tick.center.y)) }
            let i = await wait(0.9) { has($0, options) != nil }
            arrow = has(i, options)
            if arrow != nil { break }
        }
        guard let arrow else { return "✗ NOT DONE: the message's menu did not appear. Nothing was deleted." }
        let top = before?.center.y ?? 0
        guard arrow.center.y > top - 14, arrow.center.y < tick.center.y + 20 else { return "✗ NOT DONE: the menu belongs to another message. Nothing was deleted." }
        await press(arrow)
        let menu = await wait(2) { has($0, ["delete"]) != nil }
        guard let del = has(menu, ["delete"]) else {
            _ = Input.press("escape")
            return "✗ NOT DONE: the menu has no Delete. Nothing was deleted."
        }
        let deletedBefore = menu.filter { AX.norm($0.label).contains("you deleted this message") }.count
        await press(del)
        // Either the question comes at once, or first a bar with a bin.
        let ask = ["delete for everyone", "delete for me"]
        var dialog = await wait(1.5) { has($0, ask) != nil }
        if has(dialog, ask) == nil, let bin = dialog.filter({ $0.role == "AXButton" && AX.norm($0.label).hasPrefix("delete") }).max(by: { $0.frame.minY < $1.frame.minY }) {
            await press(bin)
            dialog = await wait(2) { has($0, ask) != nil }
        }
        Trace.log("wa_dialog", ["labels": dialog.filter { AX.norm($0.label).contains("delete") || AX.norm($0.label) == "cancel" }.map { "\($0.role) \($0.label)" }])
        func cancel() async {
            if let c = has(dialog, ["cancel"]) { await press(c) } else { _ = Input.press("escape") }
            // the bar that ticks messages stays open after Cancel
            let bar = await wait(1.2) { has($0, ["cancel delete"]) != nil }
            if let x = has(bar, ["cancel delete"]) { await press(x) }
        }
        // WhatsApp ticks the chosen message: it must be this one, alone.
        let whole = await readWhole() ?? []
        let marked = whole.filter { $0.role == "AXCheckBox" && AX.norm($0.label).hasPrefix("checkbox selected") }
        let right = marked.count == 1 && marked[0].center.y > top && marked[0].center.y < tick.center.y + 12
        Trace.log("wa_marked", ["count": marked.count, "y": marked.map { Int($0.center.y) }, "from": Int(top), "to": Int(tick.center.y), "ok": right])
        if dry { let l = dialog.map(\.label).filter { ask.contains(AX.norm($0)) }; await cancel(); return "dry run: right message ticked: \(right); reached \(l) for \"\(what)\" in \(chat.name), cancelled" }
        guard right else {
            await cancel()
            return "✗ NOT DONE: WhatsApp had another message selected, so Dive cancelled. Nothing was deleted."
        }
        guard let final = has(dialog, [everyone ? "delete for everyone" : "delete for me"]) else {
            let forMe = has(dialog, ["delete for me"]) != nil
            await cancel()
            return "✗ NOT DONE: WhatsApp does not offer \"Delete for \(everyone ? "everyone" : "me")\" for this message\(everyone && forMe ? " (too old); it can only be deleted for the user. Ask if they want that" : ""). Nothing was deleted."
        }
        await press(final)
        let gone = await wait(4) { i in
            i.filter { AX.norm($0.label).contains("you deleted this message") }.count > deletedBefore || (has(i, ask) == nil && !everyone)
        }
        if gone.filter({ AX.norm($0.label).contains("you deleted this message") }).count > deletedBefore || (!everyone && has(gone, ask) == nil) {
            return "✓ SEEN ON SCREEN: deleted for \(everyone ? "everyone" : "the user") in the chat with \(chat.name): \"\(what)\""
        }
        return "✗ NOT CONFIRMED: pressed Delete for \(everyone ? "everyone" : "me") in the chat with \(chat.name), but WhatsApp does not show it deleted yet. Look before trying again."
    }
}
