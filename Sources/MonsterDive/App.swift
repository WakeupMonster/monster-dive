import AppKit
import AVFoundation
import Carbon
import Combine
import SwiftUI

@main
struct Main {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

/// A panel that floats over everything and never becomes key, so the app
/// you are working in keeps its focus while Monster Dive acts.
final class PillPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: AppDelegate?
    let controller = Controller()
    var panel: PillPanel!
    var status: NSStatusItem!
    var settings: NSWindow?
    var hotKey: EventHotKeyRef?
    var phaseWatch: AnyCancellable?

    func applicationDidFinishLaunching(_ n: Notification) {
        AppDelegate.shared = self
        Trace.log("app_start", ["version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev",
                                "ax": AX.trusted, "screen": Screen.canCapture])
        makeMainMenu()
        makePanel()
        CursorOverlay.shared.install()
        makeMenu()
        registerHotKey()
        askPermissions()
        startDevInbox()
        if !controller.hasKey { openSettings() }
    }

    func makePanel() {
        let host = NSHostingView(rootView: PillView(c: controller))
        let size = NSSize(width: 600, height: 90)
        panel = PillPanel(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = host
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Above the menu bar, so the notch can sit flush on the top edge.
        // Transparent parts of the panel let clicks through to the menu bar.
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        placePanel()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.placePanel() }
        }
        panel.orderFrontRegardless()
    }

    /// Top centre of the main display, floating just below the menu bar.
    func placePanel() {
        guard let screen = NSScreen.screens.first else { return }
        let f = screen.visibleFrame
        panel.setFrameOrigin(NSPoint(x: f.midX - panel.frame.width / 2, y: f.maxY - panel.frame.height - 4))
        // Bit's screen, in global top-left points: the pixel cursor starts here.
        let top = NSScreen.screens.first?.frame.maxY ?? f.maxY
        CursorOverlay.shared.home = CGPoint(x: panel.frame.midX + 2, y: top - (panel.frame.maxY - 26))
    }

    /// Menu bar apps get no Edit menu, so ⌘V, ⌘C, ⌘X and ⌘A did nothing in
    /// the key field. This menu is never shown but routes those shortcuts.
    func makeMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Monster Dive", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    func makeMenu() {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.image = PixelArrow.menuImage(active: false)
        status.button?.toolTip = "Dive"
        phaseWatch = controller.$phase.sink { [weak self] p in
            self?.status.button?.image = PixelArrow.menuImage(active: p != .off && p != .error)
        }
        let m = NSMenu()
        m.addItem(withTitle: "Talk / Stop  (⌥Space)", action: #selector(toggle), keyEquivalent: "")
        m.addItem(withTitle: "Show or hide the pill", action: #selector(togglePill), keyEquivalent: "")
        m.addItem(.separator())
        m.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        m.addItem(withTitle: "Show trace log", action: #selector(showLog), keyEquivalent: "")
        m.addItem(.separator())
        m.addItem(withTitle: "Quit Monster Dive", action: #selector(quit), keyEquivalent: "q")
        for i in m.items { i.target = self }
        status.menu = m
    }

    @objc func toggle() { controller.toggle() }
    @objc func togglePill() { panel.isVisible ? panel.orderOut(nil) : panel.orderFrontRegardless() }
    @objc func showLog() { NSWorkspace.shared.activateFileViewerSelecting([Trace.file]) }
    @objc func quit() { controller.stop(); NSApp.terminate(nil) }

    @objc func openSettings() {
        if settings == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 680),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "Dive Settings"
            w.appearance = NSAppearance(named: .darkAqua)
            w.titlebarAppearsTransparent = true
            w.backgroundColor = NSColor(srgbRed: 0.06, green: 0.05, blue: 0.04, alpha: 1)
            w.contentView = NSHostingView(rootView: SettingsView(c: controller))
            w.isReleasedWhenClosed = false
            w.center()
            settings = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settings?.makeKeyAndOrderFront(nil)
    }

    func askPermissions() {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { ok in Trace.log("mic_permission", ["granted": ok]) }
        }
        if !AX.trusted {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
        }
        if !Screen.canCapture { CGRequestScreenCaptureAccess() }
    }

    /// ⌥Space starts or stops a voice session from any app.
    func registerHotKey() {
        var specs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            let down = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            let when = Date()
            DispatchQueue.main.async {
                guard let c = AppDelegate.shared?.controller else { return }
                down ? c.hotDown(at: when) : c.hotUp(at: when)
            }
            return noErr
        }, 2, &specs, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x4D444956), id: 1) // "MDIV"
        let status = RegisterEventHotKey(UInt32(kVK_Space), UInt32(optionKey), id, GetApplicationEventTarget(), 0, &hotKey)
        Trace.log("hotkey", ["registered": status == noErr])
    }

    /// Development only, off unless turned on with
    /// `defaults write ai.wakeupmonster.dive devInbox -bool true`:
    /// a line written to ~/Library/Application Support/Monster Dive/inbox.txt
    /// is sent as a typed request, so tasks can be tested without speaking.
    func startDevInbox() {
        guard UserDefaults.standard.bool(forKey: "devInbox") else { return }
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Monster Dive")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let inbox = dir.appendingPathComponent("inbox.txt")
        Trace.log("dev_inbox_on")
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let text = try? String(contentsOf: inbox, encoding: .utf8),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            try? FileManager.default.removeItem(at: inbox)
            let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
            Task { @MainActor in
                guard let c = self?.controller else { return }
                switch line {
                case "!down": c.hotDown()
                case "!up": c.hotUp()
                case "!toggle": c.toggle()
                case "!tap":
                    let t = Date()
                    c.hotDown(at: t)
                    c.hotUp(at: t.addingTimeInterval(0.12))
                case "!stop": c.stop()
                case "!shots": DevShots.pill()
                case "!snap": Task { await DevShots.snap() }
                case _ where line.hasPrefix("!tool "):
                    // dev: !tool NAME {json args}
                    let rest = line.dropFirst(6)
                    let name = String(rest.prefix { $0 != " " })
                    let json = rest.dropFirst(name.count).trimmingCharacters(in: .whitespaces)
                    let args = (try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]) ?? [:]
                    Task {
                        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
                        let r = await Tools.run(name, args)
                        Trace.log("dev_tool", ["name": name, "front": front, "result": String(r.text.prefix(6000))])
                    }
                case _ where line.hasPrefix("!type "):
                    // dev: type text into the front app, no model involved
                    let text = String(line.dropFirst(6))
                    Task { let r = await Tools.run("type_text", ["text": text]); Trace.log("dev_type", ["text": text, "result": r.text]) }
                case _ where line.hasPrefix("!open "):
                    let name = String(line.dropFirst(6))
                    Task { let r = await Tools.run("open_app", ["name": name]); Trace.log("dev_open", ["result": r.text]) }
                case _ where line.hasPrefix("!fly "):
                    let n = line.split(separator: " ").compactMap { Double($0) }
                    if n.count == 2 { CursorOverlay.shared.fly(to: CGPoint(x: n[0], y: n[1]), label: "Subscribe") }
                default: c.typed(line)
                }
            }
        }
    }
}
