import AppKit

/// Power moves: whole jobs done in code in one call, so the model doesn't
/// need a round trip (1-3 s) for every click. This is where Skydive-like
/// speed comes from.
enum Macros {
    // MARK: - Navigation in the current browser tab

    /// Opens `url` in the front browser's current tab (no pile of new tabs),
    /// or in a new tab when no browser is in front.
    static func go(_ url: String) async {
        if AX.frontIsBrowser {
            _ = Input.press("cmd+l")
            usleep(60_000)
            Input.type(url)
            usleep(30_000)
            _ = Input.press("return")
        } else {
            _ = await Apps.openURL(url, browser: "Google Chrome")
        }
        Tools.lastNavigation = Date()
    }

    /// Waits until the page shows at least `want` items matching `ok`
    /// (or the time runs out). Returns the last items read.
    static func settle(timeout: Double = 5, min want: Int = 1, _ ok: @escaping (AX.Item) -> Bool) async -> [AX.Item] {
        let stop = Date().addingTimeInterval(timeout)
        try? await Task.sleep(nanoseconds: 350_000_000)
        var items: [AX.Item] = []
        repeat {
            items = await MainActorHop.run { AX.items(limit: 400, budget: 0.8) }
            if items.filter(ok).count >= want { return items }
            try? await Task.sleep(nanoseconds: 250_000_000)
        } while Date() < stop
        return items
    }

    static func words(_ s: String) -> [String] {
        AX.norm(s).split(separator: " ").map(String.init).filter { $0.count > 1 }
    }

    // MARK: - add_to_cart

    static let stores: [String: String] = [
        "flipkart minutes": "https://www.flipkart.com/search?q=%@&marketplace=HYPERLOCAL",
        "minutes": "https://www.flipkart.com/search?q=%@&marketplace=HYPERLOCAL",
        "flipkart": "https://www.flipkart.com/search?q=%@",
        "amazon": "https://www.amazon.in/s?k=%@",
        "amazon fresh": "https://www.amazon.in/s?k=%@&i=nowstore",
        "blinkit": "https://blinkit.com/s/?q=%@",
        "zepto": "https://www.zeptonow.com/search?query=%@",
    ]

    static func isAdd(_ it: AX.Item) -> Bool {
        let l = AX.norm(it.label)
        return l == "add" || l == "add to cart" || l == "add to basket" || l == "add item"
    }

    static func isPlus(_ it: AX.Item) -> Bool {
        let l = it.label.trimmingCharacters(in: .whitespaces).lowercased()
        return l == "+" || l.hasPrefix("increase") || l == "add one more" || l == "increment"
    }

    static func cartCount(_ items: [AX.Item]) -> Int? {
        for it in items where AX.norm(it.label).hasPrefix("cart") {
            if let n = Int(AX.norm(it.label).split(separator: " ").first(where: { Int($0) != nil }) ?? "") { return n }
        }
        return nil
    }

    /// For each item: search, pick the product whose name matches best, press
    /// its Add (the Add closest below it), press + for the quantity, check.
    static func addToCart(store: String, items: [(String, Int)]) async -> String {
        let template = stores[store.lowercased()] ?? stores["flipkart minutes"]!
        var report: [String] = []
        for (query, asked) in items {
            let qty = min(max(1, asked), 5)   // never more than 5 packs of one thing
            let q = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
            await go(template.replacingOccurrences(of: "%@", with: q))
            let want = words(query)
            // wait for this search's own results, not the previous page's
            let page = await settle(timeout: 6) { it in
                it.inPage && it.role == "AXLink" && !want.filter(Set(words(it.label)).contains).isEmpty
            }
            let before = cartCount(page)
            // products: page links whose name shares words with the request
            let products = page.filter { $0.inPage && $0.role == "AXLink" }
                .map { ($0, want.filter(Set(words($0.label)).contains).count) }
                .filter { $0.1 > 0 }
            let adds = page.filter { $0.inPage && isAdd($0) }
            guard !adds.isEmpty else { report.append("\(query): not found (no Add buttons)"); continue }
            // best product: most matching words, then the first on the page
            let best = products.max { a, b in a.1 != b.1 ? a.1 < b.1 : a.0.frame.minY > b.0.frame.minY }?.0
            // its Add: same column, below the name, nearest
            func distance(_ a: AX.Item, to p: AX.Item) -> CGFloat {
                let dx = abs(a.frame.midX - p.frame.midX), dy = a.frame.midY - p.frame.midY
                return dy < -40 ? 9_999 : dx * 1.5 + abs(dy)
            }
            // Nothing matching the request: say so rather than adding a
            // different product (it once put grapes in for blueberries).
            guard let best else { report.append("\(query): not available on \(store) (no matching product)"); continue }
            let add = adds.min { distance($0, to: best) < distance($1, to: best) }!
            let name = best.label
            // Its own Add must be in its column: a product already in the
            // cart shows "− 1 +" instead, and the nearest Add then belongs to
            // a different product.
            if add.frame.midX < best.frame.minX - 50 || add.frame.midX > best.frame.maxX + 90 {
                report.append("\(query): \"\(name.prefix(50))\" is already in the cart (no Add on its card); left as is"); continue
            }
            if distance(add, to: best) > 600 {
                report.append("\(query): not found (\"\(best.label.prefix(40))\" has no Add nearby)"); continue
            }
            // A real click: Flipkart accepted the accessibility press and
            // ignored it, so nothing reached the cart.
            let pre = await MainActorHop.run { AX.items(limit: 400, budget: 0.8) }
            let preAdds = pre.filter(isAdd)
            let countBefore = cartCount(pre) ?? before
            await MainActorHop.run { AX.show(add.center, "Add"); Input.click(add.center) }
            try? await Task.sleep(nanoseconds: 900_000_000)
            // "Add ⌄" opens a pack-size chooser (6 or 12 units...): new Add
            // buttons appear. Pick the pack closest to the number asked for,
            // or the first (smallest) one.
            var chosen = ""
            let shown = await MainActorHop.run { AX.items(limit: 400, budget: 0.8) }
            let fresh = shown.filter { it in
                isAdd(it) && !preAdds.contains { abs($0.center.x - it.center.x) < 14 && abs($0.center.y - it.center.y) < 14 }
                    && abs(it.center.x - add.center.x) > 150   // the chooser opens beside the grid
                    && it.frame.minX > Screen.bounds.minX + Screen.bounds.width * 0.66   // in the side panel, not the suggestions row
            }
            if !fresh.isEmpty {
                let asked = Int(query.components(separatedBy: CharacterSet.decimalDigits.inverted).first { !$0.isEmpty } ?? "")
                func rowText(_ a: AX.Item) -> String {
                    shown.filter { abs($0.center.y - a.center.y) < 24 && $0.center.x < a.center.x && !isAdd($0) }.map(\.label).joined(separator: " ")
                }
                func packSize(_ a: AX.Item) -> Int? {
                    Int(rowText(a).components(separatedBy: CharacterSet.decimalDigits.inverted).first { !$0.isEmpty } ?? "")
                }
                var pick = fresh.sorted { $0.center.y < $1.center.y }[0]
                if let n = asked {
                    pick = fresh.min { abs((packSize($0) ?? 0) - n) < abs((packSize($1) ?? 0) - n) } ?? pick
                }
                chosen = rowText(pick).trimmingCharacters(in: .whitespaces)
                await MainActorHop.run { AX.show(pick.center, "Add"); Input.click(pick.center) }
                try? await Task.sleep(nanoseconds: 700_000_000)
                _ = Input.press("escape")   // close the chooser
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            var added = 1
            if qty > 1 {
                // After Add the button turns into "− 1 +". Its + often has no
                // name, so press the right end of that control.
                let after = await MainActorHop.run { AX.items(limit: 400, budget: 0.8) }
                let labelled = after.filter { $0.inPage && isPlus($0) }
                    .min { hypot($0.center.x - add.center.x, $0.center.y - add.center.y) < hypot($1.center.x - add.center.x, $1.center.y - add.center.y) }
                let plusPoint: CGPoint = {
                    if let p = labelled, hypot(p.center.x - add.center.x, p.center.y - add.center.y) < 120 { return p.center }
                    return CGPoint(x: add.frame.maxX - max(6, add.frame.height * 0.35), y: add.center.y)
                }()
                for _ in 1..<qty {
                    let c0 = await MainActorHop.run { cartCount(AX.items(limit: 200, budget: 0.4)) }
                    await MainActorHop.run { AX.show(plusPoint, "+"); Input.click(plusPoint) }
                    try? await Task.sleep(nanoseconds: 650_000_000)
                    let c1 = await MainActorHop.run { cartCount(AX.items(limit: 200, budget: 0.4)) }
                    if let a = c0, let b = c1, b > a { added += 1 } else { break }   // + did nothing: stop
                }
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
            let now = await MainActorHop.run { cartCount(AX.items(limit: 200, budget: 0.5)) }
            let check = (countBefore != nil && now != nil) ? (now! > countBefore! ? " ✓ (cart \(countBefore!)→\(now!))" : " ✗ NOT in cart (cart stayed \(now!))") : ""
            report.append("\(query): added \(added) × \"\(name.prefix(60))\"" + (chosen.isEmpty ? "" : " [\(chosen.prefix(30))]") + check)
        }
        return report.joined(separator: "\n")
    }

    // MARK: - copy_links

    static func copyLinks(url: String, contains: String, count: Int) async -> String {
        await go(url)
        _ = await settle(timeout: 6, min: count) { it in
            it.role == "AXLink" && (contains.isEmpty || ((AX.attr(it.element, "AXURL") as? URL)?.absoluteString.contains(contains) ?? false))
        }
        let ls = await MainActorHop.run { AX.links(containing: contains) }
        let top = Array(ls.prefix(max(1, count))).map(\.1)
        guard !top.isEmpty else { return "no links found on \(url)" }
        await MainActorHop.run {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(top.joined(separator: "\n"), forType: .string)
        }
        return "copied \(top.count) links:\n" + top.joined(separator: "\n")
    }

    // MARK: - gmail_draft

    static func gmailDraft(to: String, subject: String, body: String) async -> String {
        func enc(_ s: String) -> String {
            s.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? s
        }
        // {clipboard} is whatever copy_links just copied (the links).
        let clip = await MainActorHop.run { NSPasteboard.general.string(forType: .string) ?? "" }
        let body = body.replacingOccurrences(of: "{clipboard}", with: clip)
            .replacingOccurrences(of: "%0A", with: "\n").replacingOccurrences(of: "%0a", with: "\n")
        let url = "https://mail.google.com/mail/?view=cm&fs=1&to=\(enc(to))&su=\(enc(subject))&body=\(enc(body))"
        _ = await Apps.openURL(url, browser: "Google Chrome")
        Tools.lastNavigation = Date()
        _ = await settle(timeout: 6) { AX.norm($0.label) == "send" || AX.norm($0.label).hasPrefix("send ") }
        return "draft open in Gmail to \(to), subject \"\(subject)\" (Gmail saves it as a draft; not sent)"
    }

    // MARK: - read_page

    /// The page's visible words in reading order, for reading prices,
    /// times or results without a screenshot.
    static func readPage(url: String?, wait: Double = 5) async -> String {
        if let u = url, !u.isEmpty {
            await go(u)
            _ = await settle(timeout: wait, min: 25) { $0.inPage }
        }
        // Results often arrive after the page shell ("Fetching results"):
        // wait until the text stops changing (at most ~9 s more).
        var items = await MainActorHop.run { AX.items(limit: 400, budget: 1.2) }
        var last = items.filter(\.inPage).map(\.label).joined(separator: "|")
        let stop = Date().addingTimeInterval(9)
        while Date() < stop {
            try? await Task.sleep(nanoseconds: 900_000_000)
            items = await MainActorHop.run { AX.items(limit: 400, budget: 1.2) }
            let now = items.filter(\.inPage).map(\.label).joined(separator: "|")
            let loading = now.lowercased().contains("fetching") || now.lowercased().contains("loading")
            if now == last && !loading { break }
            last = now
        }
        let lines = items.filter { $0.inPage && !$0.label.isEmpty }.map(\.label)
        var out: [String] = []
        for l in lines where out.last != l { out.append(l) }
        return out.prefix(220).joined(separator: " | ")
    }
}
