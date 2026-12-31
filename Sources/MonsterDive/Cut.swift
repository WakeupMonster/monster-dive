import AVFoundation
import AppKit

/// Rough cut of raw clips: takes out the silences and the repeated takes and
/// joins what is left. The originals are only read, never changed.
enum Cut {
    struct Part { let clip: Int; var start: Double; var end: Double; var keep = true; var text = "" }
    nonisolated(unsafe) static var busy = false
    /// Tells the voice session when a long export is ready.
    nonisolated(unsafe) static var onReady: ((String) -> Void)?
    /// Tests: no Finder window.
    nonisolated(unsafe) static var quiet = false
    static let rate = 16000.0

    /// The clip's sound as 16 kHz mono.
    static func sound(_ asset: AVAsset) async throws -> [Int16] {
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return [] }
        let r = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        out.alwaysCopiesSampleData = false
        r.add(out)
        guard r.startReading() else { throw r.error ?? CocoaError(.fileReadUnknown) }
        var pcm: [Int16] = []
        while let b = out.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(b) else { continue }
            let n = CMBlockBufferGetDataLength(block)
            var chunk = [Int16](repeating: 0, count: n / 2)
            _ = chunk.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: n / 2 * 2, destination: $0.baseAddress!) }
            pcm += chunk
        }
        if r.status == .failed { throw r.error ?? CocoaError(.fileReadUnknown) }
        return pcm
    }

    /// Where somebody speaks. The line between speech and silence is set
    /// from the clip itself, so a noisy room works too.
    static func speech(_ pcm: [Int16], gap: Double) -> [(Double, Double)] {
        let step = Int(rate * 0.02)
        guard pcm.count > step * 25 else { return [] }
        var db: [Double] = []
        for i in stride(from: 0, to: pcm.count - step, by: step) {
            var s = 0.0
            for j in i..<(i + step) { let v = Double(pcm[j]) / 32768; s += v * v }
            db.append(10 * log10(s / Double(step) + 1e-10))
        }
        let sorted = db.sorted()
        let floor = sorted[sorted.count / 10], loud = sorted[sorted.count * 9 / 10]
        // No clear difference: music, or talk without a pause. Keep it all.
        guard loud - floor > 10 else { return [(0, Double(pcm.count) / rate)] }
        let line = floor + (loud - floor) * 0.4
        var out: [(Double, Double)] = []
        for (i, d) in db.enumerated() where d > line {
            let t = Double(i) * 0.02
            if let l = out.last, t - l.1 <= gap { out[out.count - 1].1 = t + 0.02 } else { out.append((t, t + 0.02)) }
        }
        let end = Double(pcm.count) / rate
        // Clicks and knocks are shorter than a word. Room around each part,
        // so no word loses its first or last sound.
        out = out.filter { $0.1 - $0.0 >= 0.18 }.map { (max(0, $0.0 - 0.12), min(end, $0.1 + 0.2)) }
        var joined: [(Double, Double)] = []
        for p in out { if let l = joined.last, p.0 <= l.1 { joined[joined.count - 1].1 = max(l.1, p.1) } else { joined.append(p) } }
        return joined
    }

    static func wav(_ pcm: ArraySlice<Int16>) -> Data {
        var d = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        let n = pcm.count * 2
        d.append(contentsOf: "RIFF".utf8); u32(36 + n); d.append(contentsOf: "WAVEfmt ".utf8); u32(16); u16(1); u16(1)
        u32(Int(rate)); u32(Int(rate) * 2); u16(2); u16(16); d.append(contentsOf: "data".utf8); u32(n)
        pcm.withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }

    /// Which parts are failed or repeated takes. Gemini hears each part on
    /// its own with a number, so its answer never depends on times.
    static func takes(_ parts: [Part], _ pcm: [[Int16]], key: String) async -> [Int: (keep: Bool, text: String)]? {
        var body: [[String: Any]] = [["text": """
        These are the spoken parts of raw video clips, in order. The speaker often says a line wrong and says it again. \
        Mark keep=false for: a line that is said again later in a better or complete way (keep only the last good take), a broken-off start, a clap, "one more time", "cut", "sorry", or talk to the camera person. \
        Keep everything else: never drop a line that is said only once. Write what is said in each part in text (short).
        """]]
        for (i, p) in parts.enumerated() {
            let s = pcm[p.clip], a = max(0, Int(p.start * rate)), b = min(s.count, Int(p.end * rate))
            guard b > a else { continue }
            body.append(["text": "Part \(i):"])
            body.append(["inlineData": ["mimeType": "audio/wav", "data": wav(s[a..<b]).base64EncodedString()]])
        }
        let req: [String: Any] = [
            "contents": [["role": "user", "parts": body]],
            "generationConfig": ["temperature": 0, "thinkingConfig": ["thinkingLevel": "low"], "responseMimeType": "application/json", "responseSchema": [
                "type": "ARRAY", "items": ["type": "OBJECT", "properties": ["part": ["type": "INTEGER"], "text": ["type": "STRING"], "keep": ["type": "BOOLEAN"]], "required": ["part", "text", "keep"]]]],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: req) else { return nil }
        for m in ["gemini-3.5-flash-lite", "gemini-3.8-flash", "gemini-3.1-flash-lite"] {
            var r = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(m):generateContent")!)
            r.httpMethod = "POST"; r.timeoutInterval = 45; r.httpBody = data
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            let t0 = Date()
            guard let (d, resp) = try? await URLSession.shared.data(for: r) else { Trace.log("cut_takes_failed", ["model": m, "status": "no answer"]); continue }
            Trace.log("cut_takes", ["model": m, "status": (resp as? HTTPURLResponse)?.statusCode ?? 0, "parts": parts.count, "ms": Int(Date().timeIntervalSince(t0) * 1000)])
            let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
            let ps = (((o?["candidates"] as? [[String: Any]])?.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]]) ?? []
            let t = ps.compactMap { $0["text"] as? String }.joined()
            guard let list = try? JSONSerialization.jsonObject(with: Data(t.utf8)) as? [[String: Any]], !list.isEmpty else {
                Trace.log("cut_takes_failed", ["model": m, "status": (resp as? HTTPURLResponse)?.statusCode ?? 0]); continue
            }
            var out: [Int: (Bool, String)] = [:]
            for x in list { if let n = x["part"] as? Int { out[n] = ((x["keep"] as? Bool) ?? true, (x["text"] as? String) ?? "") } }
            return out
        }
        return nil
    }

    static func free(_ u: URL) -> URL {
        var n = 2, v = u
        while FileManager.default.fileExists(atPath: v.path) {
            v = u.deletingLastPathComponent().appendingPathComponent("\(u.deletingPathExtension().lastPathComponent) \(n).\(u.pathExtension)"); n += 1
        }
        return v
    }

    static func size(_ t: AVAssetTrack) async throws -> (CGSize, CGAffineTransform) {
        let (n, tr) = try await t.load(.naturalSize, .preferredTransform)
        let r = CGRect(origin: .zero, size: n).applying(tr)
        return (CGSize(width: abs(r.width), height: abs(r.height)), tr)
    }

    /// Writes the kept parts, in order, into one new file.
    static func export(_ assets: [AVURLAsset], _ parts: [Part], to url: URL) async throws {
        let comp = AVMutableComposition()
        guard let v = comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let a = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw CocoaError(.fileWriteUnknown) }
        var canvas: CGSize?, looks: [(CMTimeRange, CGSize, CGAffineTransform)] = [], at = CMTime.zero, fps: Float = 0
        for p in parts {
            guard let sv = try await assets[p.clip].loadTracks(withMediaType: .video).first else { continue }
            let (s, tr) = try await size(sv)
            if canvas == nil { canvas = s; v.preferredTransform = tr; fps = try await sv.load(.nominalFrameRate) }
            let whole = try await sv.load(.timeRange)
            let r = CMTimeRange(start: CMTime(seconds: p.start, preferredTimescale: 90000), end: CMTime(seconds: p.end, preferredTimescale: 90000)).intersection(whole)
            guard r.duration > .zero else { continue }
            try v.insertTimeRange(r, of: sv, at: at)
            if let sa = try await assets[p.clip].loadTracks(withMediaType: .audio).first { try? a.insertTimeRange(r, of: sa, at: at) }
            looks.append((CMTimeRange(start: at, duration: r.duration), s, tr))
            at = at + r.duration
        }
        guard let canvas, at > .zero else { throw CocoaError(.fileReadCorruptFile) }
        guard let e = AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetHighestQuality) else { throw CocoaError(.fileWriteUnknown) }
        // Clips of different shapes or turned differently: fit each into the
        // first one's frame.
        if looks.contains(where: { $0.1 != looks[0].1 || $0.2 != looks[0].2 }) {
            let vc = AVMutableVideoComposition()
            vc.renderSize = canvas
            vc.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(24, fps.rounded())))
            vc.instructions = looks.map { range, s, tr in
                let i = AVMutableVideoCompositionInstruction(); i.timeRange = range
                let l = AVMutableVideoCompositionLayerInstruction(assetTrack: v)
                let k = min(canvas.width / s.width, canvas.height / s.height)
                l.setTransform(tr.concatenating(CGAffineTransform(scaleX: k, y: k)).concatenating(CGAffineTransform(translationX: (canvas.width - s.width * k) / 2, y: (canvas.height - s.height * k) / 2)), at: range.start)
                i.layerInstructions = [l]
                return i
            }
            e.videoComposition = vc
        }
        e.outputURL = url
        e.outputFileType = .mp4
        await e.export()
        if e.status != .completed { try? FileManager.default.removeItem(at: url); throw e.error ?? CocoaError(.fileWriteUnknown) }
    }

    static func length(_ u: URL) async -> Double { (try? await AVURLAsset(url: u).load(.duration).seconds) ?? 0 }

    static func work(_ files: [URL], gap: Double, retakes: Bool, separate: Bool, from: Double?, to: Double?, app: String) async -> String {
        let t0 = Date()
        let assets = files.map { AVURLAsset(url: $0) }
        var parts: [Part] = [], pcm: [[Int16]] = [], before = 0.0
        do {
            for (i, a) in assets.enumerated() {
                let d = try await a.load(.duration).seconds
                before += d
                let lo = min(max(0, from ?? 0), d), hi = min(max(lo, to ?? d), d)
                let s = try await sound(a)
                pcm.append(s)
                // No sound at all, or only a trim was asked: keep it whole.
                let sp = gap > 0 ? speech(s, gap: gap) : []
                let ranges = sp.isEmpty ? [(lo, hi)] : sp
                parts += ranges.map { Part(clip: i, start: max($0.0, lo), end: min($0.1, hi)) }.filter { $0.end - $0.start > 0.1 }
            }
        } catch { return "✗ NOT DONE: could not read the clips (\(error.localizedDescription)). Nothing was changed." }
        var note = ""
        if retakes, parts.count > 1, parts.count <= 250 {
            // About 6 minutes of speech fit in one question.
            let total = parts.reduce(0) { $0 + $1.end - $1.start }
            if total <= 400, let key = Keychain.read("GEMINI_API_KEY"), let r = await takes(parts, pcm, key: key) {
                for (i, x) in r where parts.indices.contains(i) { parts[i].keep = x.keep; parts[i].text = x.text }
                // An answer that drops nearly everything is a wrong answer.
                if parts.filter(\.keep).reduce(0, { $0 + $1.end - $1.start }) < total * 0.2 { for i in parts.indices { parts[i].keep = true }; note = " Repeated takes were left in (not clear which to remove)." }
            } else { note = " Repeated takes were NOT checked\(total > 400 ? " (more than 6 minutes of speech)" : "")." }
        }
        let kept = parts.filter(\.keep), gone = parts.filter { !$0.keep }
        guard !kept.isEmpty else { return "✗ NOT DONE: nothing would be left after the cut. Nothing was changed." }
        let dir = files[0].deletingLastPathComponent()
        var made: [URL] = []
        do {
            if separate || files.count == 1 {
                for (i, f) in files.enumerated() where kept.contains(where: { $0.clip == i }) {
                    let u = free(dir.appendingPathComponent("\(f.deletingPathExtension().lastPathComponent) - Dive cut.mp4"))
                    try await export(assets, kept.filter { $0.clip == i }, to: u); made.append(u)
                }
            } else {
                let u = free(dir.appendingPathComponent("\(dir.lastPathComponent) - Dive cut.mp4"))
                try await export(assets, kept, to: u); made.append(u)
            }
        } catch { return "✗ NOT DONE: the new video could not be saved (\(error.localizedDescription)). The originals are untouched." }
        var after = 0.0
        for u in made { after += await length(u) }
        Trace.log("cut_done", ["clips": files.count, "parts": parts.count, "dropped": gone.count, "before": before, "after": after, "ms": Int(Date().timeIntervalSince(t0) * 1000)])
        if quiet { print("parts:", parts.map { String(format: "%d %.1f-%.1f %@ %@", $0.clip, $0.start, $0.end, $0.keep ? "keep" : "DROP", $0.text) }.joined(separator: "\n")) }
        else { await MainActorHop.run { NSWorkspace.shared.activateFileViewerSelecting(made) } }
        var sent = ""
        if !app.isEmpty { sent = " " + (await Files.open(Files.Ask(["names": made.map(\.path)]), app: app)) }
        let dropped = gone.isEmpty ? "" : " Repeated or broken takes removed: " + gone.prefix(8).map { "\"\($0.text.prefix(50))\"" }.joined(separator: ", ") + "."
        return "✓ saved \(made.map(\.lastPathComponent).joined(separator: ", ")) in \(dir.path), shown in Finder. \(Seek.clock(before)) became \(Seek.clock(after)), \(kept.count) parts kept.\(dropped)\(note) The originals are unchanged.\(sent)"
    }

    actor Box { var text: String?; func set(_ s: String) { text = s } }

    static func run(_ q: Files.Ask, _ a: [String: Any]) async -> String {
        if busy { return "✗ NOT DONE: another cut is still running. Tell the user to wait for it." }
        var q = q
        if q.kind.isEmpty { q.kind = "video" }
        let r = await Files.find(q)
        if !r.problem.isEmpty { return "✗ NOT DONE: \(r.problem)." }
        let files = r.files.filter { Files.isKind($0, "video") && !$0.lastPathComponent.contains("- Dive cut") }
        guard !files.isEmpty else { return "✗ NOT DONE: no videos found there." }
        func n(_ k: String) -> Double? { (a[k] as? Double) ?? (a[k] as? Int).map(Double.init) }
        let trimOnly = (a["trim_only"] as? Bool) ?? false
        let gap = trimOnly ? 0 : min(3, max(0.25, n("pause_seconds") ?? 0.5))
        busy = true
        let done = Box()
        Task {
            let s = await work(files, gap: gap, retakes: !trimOnly && ((a["remove_retakes"] as? Bool) ?? true), separate: (a["separate"] as? Bool) ?? false, from: n("from_seconds"), to: n("to_seconds"), app: (a["app"] as? String) ?? "")
            busy = false
            await done.set(s)
        }
        // Short jobs answer at once; a long one reports when it is ready.
        for _ in 0..<100 {
            if let s = await done.text { return s }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        Task {
            while await done.text == nil { try? await Task.sleep(nanoseconds: 500_000_000) }
            let s = await done.text ?? ""
            Trace.log("cut_result", ["text": s])
            if quiet { print(s) }
            onReady?(s)
        }
        return "WORKING: cutting \(files.count) clips from \(r.place) in the background. Not finished yet: say it has started and that you will tell the user when the video is ready. Do not call this again."
    }
}
