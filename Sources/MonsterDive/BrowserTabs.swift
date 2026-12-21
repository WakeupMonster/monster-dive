import AppKit

/// The browser's open tabs. Before opening a site, Dive looks for a tab that
/// is already on it and switches there (the user's Gmail tab, their YouTube
/// tab), the way a person would. A new tab only when none is open or the
/// user asked for one.
/// Call on the main thread (NSAppleScript is not thread-safe).
enum BrowserTabs {
    struct Hit { let browser: String; let window: Int; let tab: Int; let url: String }

    /// Chrome-like browsers share one AppleScript dictionary.
    static let chromeLike = ["Google Chrome", "Brave Browser", "Microsoft Edge", "Arc", "Chromium", "Vivaldi"]
    static let all = chromeLike + ["Safari"]

    /// Set when macOS said no to controlling the browser (Automation off):
    /// then Dive falls back to the old way and says so once.
    nonisolated(unsafe) static var denied = false

    static func host(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if !s.contains("://") { s = "https://" + s }
        var h = URL(string: s)?.host ?? s
        if h.hasPrefix("www.") { h.removeFirst(4) }
        if h.hasPrefix("m.") { h.removeFirst(2) }
        return h
    }

    /// The address without scheme, www and a trailing slash, to compare.
    static func plain(_ raw: String) -> String {
        var s = raw.lowercased()
        for p in ["https://", "http://"] where s.hasPrefix(p) { s.removeFirst(p.count) }
        if s.hasPrefix("www.") { s.removeFirst(4) }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// Running browsers, the one in front first.
    static func running() -> [String] {
        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? ""
        let names = Set(NSWorkspace.shared.runningApplications.compactMap(\.localizedName))
        return all.filter { names.contains($0) }.sorted { a, _ in a == front }
    }

    static func run(_ source: String) -> (NSAppleEventDescriptor?, Int) {
        var err: NSDictionary?
        let out = NSAppleScript(source: source)?.executeAndReturnError(&err)
        let code = (err?[NSAppleScript.errorNumber] as? Int) ?? 0
        if code == -1743 || code == -1744 { denied = true }
        if code != 0 { Trace.log("tabs_script_error", ["code": code, "msg": "\(err?[NSAppleScript.errorMessage] ?? "")"]) }
        return (out, code)
    }

    /// Every tab's address, window by window, in one Apple event per browser.
    static func list(_ browser: String) -> [[String]] {
        let (d, _) = run("tell application \"\(browser)\" to get URL of every tab of every window")
        guard let d, d.numberOfItems > 0 else { return [] }
        var out: [[String]] = []
        for w in 1...d.numberOfItems {
            guard let win = d.atIndex(w) else { continue }
            var tabs: [String] = []
            if win.numberOfItems > 0 {
                for t in 1...win.numberOfItems { tabs.append(win.atIndex(t)?.stringValue ?? "") }
            } else if let s = win.stringValue { tabs.append(s) }
            out.append(tabs)
        }
        return out
    }

    /// The first open tab on `host` (sub-domains count: mail.google.com is
    /// not google.com, but www.youtube.com is youtube.com). The tab in front
    /// wins, then the front window's tabs, then the rest.
    static func find(host want: String, path: String? = nil) -> Hit? {
        guard !want.isEmpty else { return nil }
        let started = Date()
        defer { Trace.log("tabs_find", ["host": want, "ms": Int(Date().timeIntervalSince(started) * 1000)]) }
        for b in running() {
            let wins = list(b)
            var best: Hit?
            for (wi, tabs) in wins.enumerated() {
                for (ti, url) in tabs.enumerated() where host(url) == want {
                    let hit = Hit(browser: b, window: wi + 1, tab: ti + 1, url: url)
                    if let path, plain(url).contains(path) { return hit }   // the very page wins
                    if best == nil { best = hit }
                }
            }
            if let best { return best }
        }
        return nil
    }

    /// Sends a found tab to a new address without typing anything, so no
    /// keystroke can land in another window. Returns false if it failed.
    static func navigate(_ h: Hit, to url: String) -> Bool {
        let u = url.replacingOccurrences(of: "\\", with: "%5C").replacingOccurrences(of: "\"", with: "%22")
        let script = h.browser == "Safari"
            ? "tell application \"Safari\" to set URL of tab \(h.tab) of window \(h.window) to \"\(u)\""
            : "tell application \"\(h.browser)\" to set URL of tab \(h.tab) of window \(h.window) to \"\(u)\""
        return run(script).1 == 0
    }

    /// Brings a found tab to the front (its window too) and waits a moment.
    static func focus(_ h: Hit) {
        let script: String
        if h.browser == "Safari" {
            script = """
            tell application "Safari"
              set w to window \(h.window)
              set current tab of w to tab \(h.tab) of w
              set index of w to 1
              activate
            end tell
            """
        } else if h.browser == "Arc" {
            script = """
            tell application "Arc"
              tell tab \(h.tab) of window \(h.window) to select
              activate
            end tell
            """
        } else {
            script = """
            tell application "\(h.browser)"
              set w to window \(h.window)
              set active tab index of w to \(h.tab)
              set index of w to 1
              activate
            end tell
            """
        }
        _ = run(script)
        // AppleScript's activate can leave the window behind ours: ask the app too.
        NSWorkspace.shared.runningApplications.first { $0.localizedName == h.browser }?.activate()
        Trace.log("tab_reused", ["browser": h.browser, "url": h.url])
    }
}
