import AppKit
import CoreGraphics

/// Keyboard, mouse and scroll events posted the way a person's would be.
enum Input {
    static let keyCodes: [String: CGKeyCode] = {
        var k: [String: CGKeyCode] = [
            "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51,
            "escape": 53, "esc": 53, "forwarddelete": 117, "home": 115, "end": 119,
            "pageup": 116, "pagedown": 121, "left": 123, "right": 124, "down": 125, "up": 126,
            "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100,
            "-": 27, "=": 24, "[": 33, "]": 30, ";": 41, "'": 39, ",": 43, ".": 47, "/": 44, "\\": 42, "`": 50,
        ]
        let letters: [CGKeyCode] = [0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6]
        for (i, c) in letters.enumerated() { k[String(UnicodeScalar(97 + i)!)] = c }
        let digits: [CGKeyCode] = [29, 18, 19, 20, 21, 23, 22, 26, 28, 25]
        for (i, c) in digits.enumerated() { k[String(i)] = c }
        return k
    }()

    static let modifiers: [String: CGEventFlags] = [
        "cmd": .maskCommand, "command": .maskCommand, "ctrl": .maskControl, "control": .maskControl,
        "alt": .maskAlternate, "option": .maskAlternate, "opt": .maskAlternate, "shift": .maskShift,
        "fn": .maskSecondaryFn,
    ]

    /// "cmd+l", "return", "cmd+shift+t". Returns an error text or nil.
    static func press(_ combo: String) -> String? {
        let parts = combo.lowercased().replacingOccurrences(of: " ", with: "")
            .split(separator: "+").map(String.init)
        var flags = CGEventFlags()
        var key: CGKeyCode?
        for p in parts {
            if let m = modifiers[p] { flags.insert(m) } else if let c = keyCodes[p] { key = c } else { return "unknown key \(p)" }
        }
        guard let code = key else { return "no key in \(combo)" }
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down) else { return "event failed" }
            e.flags = flags
            e.post(tap: .cghidEventTap)
            usleep(8_000)
        }
        return nil
    }

    /// Types any text (Hindi, emoji, English) without depending on the keyboard layout.
    static func type(_ text: String) {
        let src = CGEventSource(stateID: .hidSystemState)
        let units = Array(text.utf16)
        var i = 0
        while i < units.count {
            var chunk = Array(units[i..<min(i + 16, units.count)])
            // Never split a surrogate pair.
            if let last = chunk.last, UTF16.isLeadSurrogate(last), i + chunk.count < units.count {
                chunk.removeLast()
            }
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down)
                e?.flags = []
                chunk.withUnsafeBufferPointer { e?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: $0.baseAddress) }
                e?.post(tap: .cghidEventTap)
            }
            usleep(6_000)
            i += chunk.count
        }
    }

    /// Clicks at a global point (top-left origin). Moves the cursor there first.
    static func click(_ p: CGPoint, double: Bool = false, right: Bool = false) {
        // Put the person's pointer back afterwards: Dive's own (drawn)
        // cursor shows where it clicked, the real one stays theirs.
        let home = CGEvent(source: nil)?.location
        defer {
            if let h = home {
                usleep(15_000)
                CGWarpMouseCursorPosition(h)
                CGAssociateMouseAndMouseCursorPosition(1)
            }
        }
        CGWarpMouseCursorPosition(p)
        CGAssociateMouseAndMouseCursorPosition(1)
        let src = CGEventSource(stateID: .hidSystemState)
        let (downT, upT): (CGEventType, CGEventType) = right ? (.rightMouseDown, .rightMouseUp) : (.leftMouseDown, .leftMouseUp)
        let button: CGMouseButton = right ? .right : .left
        CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: button)?.post(tap: .cghidEventTap)
        usleep(20_000)
        for n in 1...(double ? 2 : 1) {
            for t in [downT, upT] {
                let e = CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: p, mouseButton: button)
                e?.setIntegerValueField(.mouseEventClickState, value: Int64(n))
                e?.post(tap: .cghidEventTap)
                usleep(12_000)
            }
        }
    }

    /// Scrolls the window under the pointer (or at `at`). Positive lines go down.
    static func scroll(lines: Int, at: CGPoint? = nil) {
        if let p = at { CGWarpMouseCursorPosition(p); CGAssociateMouseAndMouseCursorPosition(1) }
        let steps = max(1, abs(lines) / 3)
        for _ in 0..<steps {
            let e = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                            wheel1: Int32(lines > 0 ? -3 : 3), wheel2: 0, wheel3: 0)
            e?.post(tap: .cghidEventTap)
            usleep(12_000)
        }
    }
}
