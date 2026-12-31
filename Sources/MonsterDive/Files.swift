import AppKit
import UniformTypeIdentifiers

/// Finds the user's files by the names they say ("Downloads mein Boom Plus
/// Bold folder ki saari videos") and hands them to any app.
enum Files {
    static let fm = FileManager.default
    static let home = URL(fileURLWithPath: NSHomeDirectory())
    static let places: [String: String] = [
        "downloads": "Downloads", "download": "Downloads", "desktop": "Desktop", "documents": "Documents", "document": "Documents",
        "movies": "Movies", "videos": "Movies", "pictures": "Pictures", "photos": "Pictures", "music": "Music", "home": "",
    ]

    /// "Doom + Board" is said "doom plus board".
    static func spoken(_ s: String) -> String {
        AX.norm(s.replacingOccurrences(of: "+", with: " plus ").replacingOccurrences(of: "&", with: " and "))
    }
    /// 0 (the same) to 1 (nothing alike), spaces ignored.
    static func gap(_ a: String, _ b: String) -> Double {
        let x = a.replacingOccurrences(of: " ", with: ""), y = b.replacingOccurrences(of: " ", with: "")
        guard !x.isEmpty, !y.isEmpty else { return 1 }
        return Double(Handles.distance(x, y)) / Double(max(x.count, y.count))
    }
    static func isFolder(_ u: URL) -> Bool { (try? u.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])).map { $0.isDirectory == true && $0.isPackage != true } ?? false }
    static func inside(_ u: URL) throws -> [URL] {
        try fm.contentsOfDirectory(at: u, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey, .contentModificationDateKey, .fileSizeKey], options: [.skipsHiddenFiles])
    }

    /// What is picked in Finder, or the folder its front window shows.
    static func finder(selection: Bool) -> [URL] {
        let what = selection ? "selection as alias list" : "{insertion location as alias}"
        let r = SystemTools.osa("""
        tell application "Finder"
          set o to ""
          repeat with f in (get \(what))
            set o to o & POSIX path of f & linefeed
          end repeat
          return o
        end tell
        """)
        return r.split(separator: "\n").map(String.init).filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0) }
    }

    /// The folder the user means. A problem text when it is not clear.
    static func folder(_ raw: String) -> (url: URL?, problem: String) {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return (home.appendingPathComponent("Downloads"), "") }
        if t.hasPrefix("/") || t.hasPrefix("~") {
            let u = URL(fileURLWithPath: (t as NSString).expandingTildeInPath)
            if isFolder(u) { return (u, "") }
        }
        // "Downloads/Doom + Board": the last part, inside the first.
        var parts = t.split(separator: "/").map(String.init).filter { $0 != "~" }
        var base: URL?
        if let f = parts.first, let p = places[AX.norm(f).replacingOccurrences(of: " folder", with: "")] {
            base = p.isEmpty ? home : home.appendingPathComponent(p)
            parts.removeFirst()
            if parts.isEmpty { return (base, "") }
        }
        var want = spoken(parts.last ?? t)
        if want.hasSuffix(" folder") { want = String(want.dropLast(7)) }
        var pool: [URL] = []
        for b in base.map({ [$0] }) ?? ["Downloads", "Desktop", "Documents", "Movies"].map(home.appendingPathComponent) {
            guard let top = try? inside(b) else { continue }
            let dirs = top.filter(isFolder)
            pool += dirs
            for d in dirs.prefix(80) { pool += ((try? inside(d)) ?? []).filter(isFolder).prefix(60) }
        }
        // The same name first, then one that starts with it, then the
        // closest-sounding one.
        let named = pool.map { ($0, spoken($0.lastPathComponent)) }
        if let u = named.first(where: { $0.1 == want })?.0 { return (u, "") }
        let starts = named.filter { $0.1.hasPrefix(want) }
        if starts.count == 1 { return (starts[0].0, "") }
        let near = named.map { ($0.0, gap($0.1, want)) }.filter { $0.1 <= 0.34 }.sorted { $0.1 < $1.1 }
        if let n = near.first, near.count == 1 || near[1].1 - n.1 > 0.05 { return (n.0, "") }
        let ideas = (starts.map(\.0) + near.map(\.0)).prefix(5).map(\.lastPathComponent)
        return (nil, ideas.isEmpty ? "no folder called \(t) in Downloads, Desktop, Documents or Movies" : "several folders are close to \(t): \(ideas.joined(separator: ", ")). Ask the user which one")
    }

    static func isKind(_ u: URL, _ kind: String) -> Bool {
        let k = kind.lowercased()
        if k.isEmpty || k == "any" || k == "all" { return true }
        if k.hasPrefix("folder") { return isFolder(u) }
        guard let t = UTType(filenameExtension: u.pathExtension) else { return false }
        if k.hasPrefix("video") || k.hasPrefix("clip") || k.hasPrefix("movie") { return t.conforms(to: .movie) }
        if k.hasPrefix("image") || k.hasPrefix("photo") || k.hasPrefix("picture") { return t.conforms(to: .image) }
        if k.hasPrefix("audio") || k.hasPrefix("song") || k.hasPrefix("music") { return t.conforms(to: .audio) }
        return u.pathExtension.lowercased() == k.replacingOccurrences(of: ".", with: "")
    }

    struct Ask {
        var folder = "", names: [String] = [], kind = "", newest = 0
        init(_ a: [String: Any]) {
            folder = (a["folder"] as? String) ?? ""
            names = (a["names"] as? [String]) ?? (a["names"] as? String).map { [$0] } ?? []
            kind = (a["kind"] as? String) ?? ""
            newest = (a["newest"] as? Int) ?? Int((a["newest"] as? Double) ?? 0)
        }
    }

    static func find(_ q: Ask) async -> (files: [URL], place: String, problem: String) {
        let f = AX.norm(q.folder)
        if f.contains("selection") || f.contains("selected") {
            let s = await MainActorHop.run { finder(selection: true) }
            return s.isEmpty ? ([], "", "nothing is selected in Finder") : (s, "the Finder selection", "")
        }
        // Whole paths need no search.
        let paths = q.names.filter { $0.hasPrefix("/") || $0.hasPrefix("~") }.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        if !q.names.isEmpty, paths.count == q.names.count {
            let gone = paths.filter { !fm.fileExists(atPath: $0.path) }
            return gone.isEmpty ? (paths, paths[0].deletingLastPathComponent().path, "") : ([], "", "no file \(gone[0].path)")
        }
        let dir: URL
        if f == "finder" || f == "this folder" || f == "open folder" {
            guard let u = await MainActorHop.run({ finder(selection: false) }).first else { return ([], "", "no folder is open in Finder") }
            dir = u
        } else {
            let r = folder(q.folder)
            guard let u = r.url else { return ([], "", r.problem) }
            dir = u
        }
        let all: [URL]
        do { all = try inside(dir) } catch {
            return ([], dir.path, "macOS does not let Monster Dive read \(dir.path). The user must allow it in System Settings, Privacy & Security, Files and Folders")
        }
        var hits = all.filter { isKind($0, q.kind) }
        if !q.names.isEmpty {
            var out: [URL] = []
            for n in q.names {
                let w = spoken((n as NSString).deletingPathExtension)
                func name(_ u: URL) -> String { spoken(u.deletingPathExtension().lastPathComponent) }
                let exact = hits.filter { $0.lastPathComponent == n || name($0) == w }
                let part = hits.filter { name($0).contains(w) }
                let close = hits.map { ($0, gap(name($0), w)) }.filter { $0.1 <= 0.3 }.min { $0.1 < $1.1 }.map { [$0.0] } ?? []
                let got = !exact.isEmpty ? exact : !part.isEmpty ? part : close
                if got.isEmpty { return ([], dir.path, "no file called \(n) in \(dir.lastPathComponent). It has: \(all.prefix(20).map(\.lastPathComponent).joined(separator: ", "))") }
                out += got.filter { !out.contains($0) }
            }
            hits = out
        }
        func date(_ u: URL) -> Date { (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast }
        if q.newest > 0 { hits = Array(hits.sorted { date($0) > date($1) }.prefix(q.newest)) }
        else if q.names.isEmpty { hits.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending } }
        if hits.isEmpty { return ([], dir.path, "no \(q.kind.isEmpty ? "files" : q.kind) in \(dir.path). It has: \(all.prefix(20).map(\.lastPathComponent).joined(separator: ", "))") }
        return (hits, dir.path, "")
    }

    static func list(_ q: Ask) async -> String {
        let r = await find(q)
        if !r.problem.isEmpty { return "✗ NOT FOUND: \(r.problem)." }
        let lines = r.files.prefix(60).map { u -> String in
            let v = try? u.resourceValues(forKeys: [.fileSizeKey])
            return isFolder(u) ? "\(u.lastPathComponent)/" : "\(u.lastPathComponent) (\(ByteCountFormatter.string(fromByteCount: Int64(v?.fileSize ?? 0), countStyle: .file)))"
        }
        return "\(r.files.count) in \(r.place):\n" + lines.joined(separator: "\n")
    }

    /// Opens files (or a folder) in their own app or a named one.
    static func open(_ q: Ask, app: String) async -> String {
        // "Open the X folder": show the folder itself in Finder.
        if q.names.isEmpty, q.kind.isEmpty, q.newest == 0, app.isEmpty || AX.norm(app) == "finder", !AX.norm(q.folder).contains("select") {
            let r = folder(q.folder)
            guard let u = r.url else { return "✗ NOT DONE: \(r.problem)." }
            let ok = await MainActorHop.run { NSWorkspace.shared.open(u) }
            return ok ? "✓ opened the folder \(u.path) in Finder" : "✗ NOT DONE: Finder could not open \(u.path)."
        }
        let r = await find(q)
        if !r.problem.isEmpty { return "✗ NOT DONE: \(r.problem)." }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        do {
            if app.isEmpty {
                for u in r.files.prefix(20) { _ = try await NSWorkspace.shared.open(u, configuration: cfg) }
                return "opened \(min(20, r.files.count)) files in their usual app"
            }
            guard let a = Apps.findApp(app) else { return "✗ NOT DONE: no app called \(app) is installed." }
            let run = try await NSWorkspace.shared.open(r.files, withApplicationAt: a, configuration: cfg)
            await Apps.waitReady(run)
            return "handed \(r.files.count) files to \(a.deletingPathExtension().lastPathComponent). Look to check they arrived before you say so."
        } catch { return "✗ NOT DONE: \(error.localizedDescription)" }
    }
}

/// A real drag of real files, like picking them up in Finder and dropping
/// them on another app. A small tile holding the files appears, the pointer
/// picks it up and carries it; macOS then says whether the app took them.
final class FileDrag: NSView, NSDraggingSource {
    private let urls: [URL]
    private var began = false
    nonisolated(unsafe) static var result: NSDragOperation?
    nonisolated(unsafe) static var started = false

    init(_ urls: [URL], frame: NSRect) { self.urls = urls; super.init(frame: frame) }
    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ r: NSRect) {
        NSWorkspace.shared.icon(forFiles: urls.map(\.path))?.draw(in: bounds.insetBy(dx: 4, dy: 4))
    }
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {
        guard !began else { return }
        began = true
        let items = urls.enumerated().map { i, u -> NSDraggingItem in
            let d = NSDraggingItem(pasteboardWriter: u as NSURL)
            let o = CGFloat(min(i, 4)) * 4
            d.setDraggingFrame(bounds.insetBy(dx: 4, dy: 4).offsetBy(dx: o, dy: -o), contents: NSWorkspace.shared.icon(forFile: u.path))
            return d
        }
        beginDraggingSession(with: items, event: event, source: self)
        Self.started = true
        // The drag carries on without the tile.
        window?.ignoresMouseEvents = true
        window?.alphaValue = 0
    }
    /// Always a copy: the user's originals never move.
    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { .copy }
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation: NSDragOperation) { Self.result = operation }

    /// Drops the files at a global point (top-left origin).
    static func drop(_ urls: [URL], at p: CGPoint) async -> NSDragOperation? {
        result = nil; started = false
        let b = Screen.bounds
        // The tile starts a little away from the target, never on it.
        let start = CGPoint(x: min(max(p.x - 170, b.minX + 40), b.maxX - 40), y: p.y - 130 > b.minY + 60 ? p.y - 130 : p.y + 130)
        let panel = await MainActorHop.run { () -> NSPanel in
            Input.letThrough(p)
            let top = NSScreen.screens.first?.frame.maxY ?? 0
            let f = NSRect(x: start.x - 28, y: top - start.y - 28, width: 56, height: 56)
            let w = NSPanel(contentRect: f, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            w.isOpaque = false; w.backgroundColor = .clear; w.level = .screenSaver
            w.isReleasedWhenClosed = false
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            w.contentView = FileDrag(urls, frame: NSRect(origin: .zero, size: f.size))
            w.orderFrontRegardless()
            return w
        }
        try? await Task.sleep(nanoseconds: 180_000_000)
        await Input.dragPath(from: start, to: p, hold: 0.05, settle: 0.45)
        for _ in 0..<40 where started && result == nil { try? await Task.sleep(nanoseconds: 50_000_000) }
        await MainActorHop.run { panel.orderOut(nil); Input.restoreThrough() }
        return started ? result : nil
    }

    /// `to`: a name or #number on screen; `app`: brought to the front first.
    static func run(_ q: Files.Ask, to target: String, app: String, x: Double?, y: Double?) async -> String {
        let r = await Files.find(q)
        if !r.problem.isEmpty { return "✗ NOT DONE: \(r.problem). Nothing was dragged." }
        if !app.isEmpty, AX.norm(NSWorkspace.shared.frontmostApplication?.localizedName ?? "") != AX.norm(app) {
            let o = await Apps.open(app)
            if o.hasPrefix("error") { return "✗ NOT DONE: \(o). Nothing was dragged." }
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        var p: CGPoint?, where_ = "the middle of the window"
        if let x, let y {
            let b = Screen.bounds
            p = CGPoint(x: b.minX + x / 1000 * b.width, y: b.minY + y / 1000 * b.height); where_ = "that spot"
        } else if !target.isEmpty {
            guard let it = await MainActorHop.run({ Tools.item(target) }) else {
                return "✗ NOT DONE: nothing called \"\(target)\" in the front window. Nothing was dragged. Look with picture true, then give x and y of the place to drop."
            }
            p = it.center; where_ = "\"\(it.label)\""
        } else { p = await MainActorHop.run { Input.frontWindowCenter() } }
        guard let p else { return "✗ NOT DONE: no window to drop into. Nothing was dragged." }
        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "the app"
        AX.show(p, "\(r.files.count) files")
        let op = await drop(r.files, at: p)
        Trace.log("file_drag", ["files": r.files.count, "app": front, "started": started, "op": Int(op?.rawValue ?? 0)])
        guard let op else { return "✗ NOT DONE: the drag did not start (the user may have moved the mouse). Try once more." }
        if op.isEmpty { return "✗ NOT DONE: \(front) did not take the files at \(where_). Look with picture true and drop on the place that accepts files (a timeline, an upload box, a media area) with x and y, or use open_files with app." }
        return "✓ \(front) accepted \(r.files.count) files dropped on \(where_): \(r.files.prefix(8).map(\.lastPathComponent).joined(separator: ", ")). Look to see that they show."
    }
}
