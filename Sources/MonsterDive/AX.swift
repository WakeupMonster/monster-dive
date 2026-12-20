import AppKit
import ApplicationServices

/// Reads the front app's window through macOS accessibility: no screenshot,
/// no model round trip. Buttons, links and fields are found by their names.
enum AX {
    struct Item {
        let element: AXUIElement
        let role: String
        let label: String
        let frame: CGRect
        var inPage = false
        var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
        var isField: Bool { ["AXTextField", "AXSearchField", "AXTextArea", "AXComboBox"].contains(role) }
    }

    static var trusted: Bool { AXIsProcessTrusted() }

    /// The last `look` result, so the model can click "#12".
    static var lastItems: [Item] = []

    static let actionable: Set<String> = [
        "AXButton", "AXLink", "AXTextField", "AXSearchField", "AXTextArea", "AXComboBox", "AXMenuItem",
        "AXMenuBarItem", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXTab", "AXCell", "AXRow",
        "AXImage", "AXDisclosureTriangle", "AXSlider", "AXIncrementor", "AXMenuButton", "AXStaticText",
        "AXHeading",
    ]

    static func attr(_ e: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }

    static func string(_ e: AXUIElement, _ name: String) -> String {
        (attr(e, name) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    static func frame(_ e: AXUIElement) -> CGRect? {
        guard let p = attr(e, kAXPositionAttribute), let s = attr(e, kAXSizeAttribute) else { return nil }
        var pt = CGPoint.zero, sz = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &pt)
        AXValueGetValue(s as! AXValue, .cgSize, &sz)
        return CGRect(origin: pt, size: sz)
    }

    static func label(_ e: AXUIElement, role: String) -> String {
        for key in [kAXTitleAttribute, kAXDescriptionAttribute, "AXPlaceholderValue", kAXHelpAttribute] {
            let s = string(e, key)
            if !s.isEmpty { return s }
        }
        if role == "AXStaticText" || role == "AXHeading" || role == "AXLink" || role == "AXCell" {
            let v = string(e, kAXValueAttribute)
            if !v.isEmpty { return v }
        }
        // A link or button whose name is in a child text.
        if role == "AXLink" || role == "AXButton" || role == "AXCell" || role == "AXRow" {
            if let kids = attr(e, kAXChildrenAttribute) as? [AXUIElement] {
                for k in kids.prefix(4) {
                    let v = string(k, kAXValueAttribute)
                    if !v.isEmpty { return v }
                    let t = string(k, kAXTitleAttribute)
                    if !t.isEmpty { return t }
                }
            }
        }
        return ""
    }

    static func frontApp() -> NSRunningApplication? { NSWorkspace.shared.frontmostApplication }

    /// Chrome, Edge, Brave and Electron apps only build their web
    /// accessibility tree once an assistive app asks for it.
    static func wakeWebTree(_ app: AXUIElement) {
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    /// Visible, named elements of the front window, in reading order.
    static func items(limit: Int = 400, budget: TimeInterval = 0.35) -> [Item] {
        guard let app = frontApp() else { return [] }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.25)
        wakeWebTree(root)
        let window = (attr(root, kAXFocusedWindowAttribute) as! AXUIElement?)
            ?? (attr(root, kAXMainWindowAttribute) as! AXUIElement?)
        guard let win = window else { return [] }
        let winFrame = frame(win) ?? .infinite
        // Only what is on screen right now: rows scrolled out of view
        // cost tokens and lead the model to click things it can't see.
        let visible = Screen.bounds
        let deadline = Date().addingTimeInterval(budget)
        // Web page content first, the browser's own buttons and tabs after,
        // so "the first video" never matches a tab with the same title.
        var page: [Item] = [], chrome: [Item] = []
        var queue: [(AXUIElement, Bool)] = [(win, false)]
        var visited = 0
        while !queue.isEmpty, page.count + chrome.count < limit, Date() < deadline, visited < 6000 {
            let (e, inPage) = queue.removeFirst()
            visited += 1
            let role = string(e, kAXRoleAttribute)
            let nowInPage = inPage || role == "AXWebArea"
            if actionable.contains(role), let f = frame(e), f.width > 2, f.height > 2,
               f.intersects(winFrame), f.intersects(visible) {
                let l = label(e, role: role)
                if !l.isEmpty || role == "AXTextField" || role == "AXSearchField" || role == "AXTextArea" {
                    let it = Item(element: e, role: role, label: String(l.prefix(80)), frame: f, inPage: nowInPage)
                    if nowInPage { page.append(it) } else { chrome.append(it) }
                }
            }
            if let kids = attr(e, kAXChildrenAttribute) as? [AXUIElement] {
                queue.append(contentsOf: kids.map { ($0, nowInPage) })
            }
        }
        // Plain text that only repeats a nearby link's name adds nothing.
        let linkNames = Set(page.filter { $0.role != "AXStaticText" }.map { norm($0.label) })
        page = page.filter { $0.role != "AXStaticText" || !linkNames.contains(norm($0.label)) }
        return Array((page + chrome.prefix(page.isEmpty ? 60 : 10)).prefix(80))
    }

    static let browsers: Set<String> = ["com.google.Chrome", "com.apple.Safari", "company.thebrowser.Browser",
                                        "com.brave.Browser", "com.microsoft.edgemac", "org.mozilla.firefox",
                                        "com.google.Chrome.canary", "com.vivaldi.Vivaldi", "com.operasoftware.Opera"]
    static var frontIsBrowser: Bool { browsers.contains(frontApp()?.bundleIdentifier ?? "") }

    /// The text the model reads in `look`: one line per element, numbered.
    static func describe(_ items: [Item], screen: CGRect) -> String {
        items.enumerated().map { i, it in
            let x = Int((it.center.x - screen.minX) / screen.width * 1000)
            let y = Int((it.center.y - screen.minY) / screen.height * 1000)
            let short = it.role.replacingOccurrences(of: "AX", with: "").lowercased()
            return "#\(i) \(it.inPage ? "" : "browser-")\(short) \"\(it.label)\" @\(x),\(y)"
        }.joined(separator: "\n")
    }

    static func norm(_ s: String) -> String {
        s.lowercased().folding(options: [.diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Best element for a spoken name: exact, then starts with, then contains.
    static func find(_ target: String, in items: [Item]) -> Item? {
        let t = norm(target)
        guard !t.isEmpty else { return nil }
        func score(_ it: Item) -> Int {
            let l = norm(it.label)
            guard !l.isEmpty else { return 0 }
            var s = 0
            if l == t { s = 100 } else if l.hasPrefix(t) { s = 70 } else if l.contains(t) { s = 50 }
            else if t.contains(l), l.count >= 3 { s = 30 } else { return 0 }
            if ["AXButton", "AXLink", "AXMenuItem", "AXTab", "AXSearchField", "AXTextField"].contains(it.role) { s += 10 }
            if it.role == "AXStaticText" { s -= 5 }
            if it.inPage { s += 5 }
            return s
        }
        return items.map { ($0, score($0)) }.filter { $0.1 > 0 }.max { $0.1 < $1.1 }?.0
    }

    /// Press (or focus, for a field) an element. Falls back to a real click.
    /// Shows Dive's pixel cursor flying to a point (global, top-left).
    static func show(_ p: CGPoint, _ label: String) {
        let short = label.count > 28 ? String(label.prefix(27)) + "…" : label
        DispatchQueue.main.async { CursorOverlay.shared.fly(to: p, label: short) }
    }

    static func activate(_ it: Item) -> String {
        show(it.center, it.label)
        if it.isField {
            AXUIElementSetAttributeValue(it.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            Input.click(it.center)
            return "focused \(it.role) \"\(it.label)\""
        }
        let r = AXUIElementPerformAction(it.element, kAXPressAction as CFString)
        if r == .success { return "pressed \"\(it.label)\"" }
        Input.click(it.center)
        return "clicked \"\(it.label)\""
    }
}
