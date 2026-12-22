import AVFoundation

/// Microphone in (16 kHz PCM16 for Gemini Live) and the model's voice out
/// (24 kHz PCM16), on one engine with Apple's echo cancellation so the model
/// never hears itself.
final class Audio {
    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    private let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!
    private let micFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    private var converter: AVAudioConverter?
    private var pending = Data()
    var onMic: ((Data) -> Void)?
    var onLevel: ((Float) -> Void)?
    private(set) var running = false
    /// Apple's echo cancellation is on. Without it the microphone pauses
    /// while the model talks, so it never hears its own voice.
    private(set) var echoCancelled = false
    private var scheduled = 0
    private var lastPlayedAt = Date.distantPast
    var speaking: Bool { scheduled > 0 || Date().timeIntervalSince(lastPlayedAt) < 0.3 }

    /// Ways to join Dive's voice to the speakers with echo cancellation on;
    /// which one macOS accepts depends on the microphone and speakers. The
    /// one that worked last is tried first. When all fail, they are not tried
    /// again until the app restarts or the devices change (it used to be
    /// remembered for ever, so every video playing went into the request).
    enum Wiring: Int, CaseIterable { case asMic, micRateMono, micRateStereo, plain }
    private static var failedOn: String?
    private static let wiringKey = "voiceProcessingWiring"

    private static func devices() -> String {
        [AVCaptureDevice.default(for: .audio)?.uniqueID ?? "", SystemSound.outputName()].joined(separator: "|")
    }

    func start() throws {
        guard !running else { return }
        let now = Audio.devices()
        if Audio.failedOn != now {
            let last = Wiring(rawValue: UserDefaults.standard.integer(forKey: Audio.wiringKey)) ?? .asMic
            for w in [last] + Wiring.allCases.filter({ $0 != last }) {
                do {
                    try startEngine(voiceProcessing: true, wiring: w)
                    UserDefaults.standard.set(w.rawValue, forKey: Audio.wiringKey)
                    return
                } catch {
                    Trace.log("audio_vp_failed", ["wiring": "\(w)", "error": "\(error)"])
                    teardown()
                }
            }
            Audio.failedOn = now
        }
        try startEngine(voiceProcessing: false)
    }

    /// Always a fresh engine: a failed start must not leave a tap or node behind.
    private func startEngine(voiceProcessing: Bool, wiring: Wiring = .plain) throws {
        engine = AVAudioEngine()
        player = AVAudioPlayerNode()
        let input = engine.inputNode
        if voiceProcessing {
            try input.setVoiceProcessingEnabled(true)
            // Other sound on the Mac is turned down only a little while listening.
            input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: true, duckingLevel: .min)
        }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: outFormat)
        let inFormat = input.outputFormat(forBus: 0)
        if voiceProcessing {
            let rate = inFormat.sampleRate > 0 ? inFormat.sampleRate : 48_000
            switch wiring {
            // Echo cancellation needs the same format on both sides
            // ("client-side input and output formats do not match", -10875).
            case .asMic: engine.connect(engine.mainMixerNode, to: engine.outputNode, format: inFormat.sampleRate > 0 && inFormat.channelCount > 0 ? inFormat : nil)
            case .micRateMono: engine.connect(engine.mainMixerNode, to: engine.outputNode, format: AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
            case .micRateStereo: engine.connect(engine.mainMixerNode, to: engine.outputNode, format: AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
            case .plain: break
            }
        }
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else {
            throw NSError(domain: "MonsterDive", code: 1, userInfo: [NSLocalizedDescriptionKey: "No microphone input found"])
        }
        converter = AVAudioConverter(from: inFormat, to: micFormat)
        // Echo cancellation can add channels; the clean voice is the first.
        if inFormat.channelCount > 1 { converter?.channelMap = [0] }
        input.installTap(onBus: 0, bufferSize: 1024, format: inFormat) { [weak self] buf, _ in
            self?.convert(buf)
        }
        engine.prepare()
        do { try engine.start() } catch { input.removeTap(onBus: 0); throw error }
        player.play()
        running = true
        echoCancelled = voiceProcessing
        Trace.log("audio_start", ["in_rate": inFormat.sampleRate, "in_channels": inFormat.channelCount,
                                  "echo_cancel": voiceProcessing, "wiring": voiceProcessing ? "\(wiring)" : "none"])
    }

    private func teardown() {
        engine.inputNode.removeTap(onBus: 0)
        player.stop()
        engine.stop()
        engine.reset()
    }

    func stop() {
        guard running else { return }
        teardown()
        running = false
        pending.removeAll()
        Trace.log("audio_stop")
    }

    private func convert(_ buf: AVAudioPCMBuffer) {
        guard let conv = converter else { return }
        let ratio = micFormat.sampleRate / buf.format.sampleRate
        let cap = AVAudioFrameCount(Double(buf.frameLength) * ratio + 32)
        guard let out = AVAudioPCMBuffer(pcmFormat: micFormat, frameCapacity: cap) else { return }
        var fed = false
        var err: NSError?
        conv.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buf
        }
        guard err == nil, out.frameLength > 0, let ch = out.int16ChannelData else { return }
        let n = Int(out.frameLength)
        var peak: Int16 = 0
        for i in 0..<n { peak = max(peak, abs(ch[0][i] == Int16.min ? Int16.max : ch[0][i])) }
        onLevel?(Float(peak) / Float(Int16.max))
        pending.append(Data(bytes: ch[0], count: n * 2))
        // ~40 ms per message: small enough to feel instant.
        while pending.count >= 1280 {
            // No echo cancellation: send silence while the model speaks.
            if !echoCancelled && speaking {
                onMic?(Data(count: 1280))
            } else {
                onMic?(pending.prefix(1280))
            }
            pending.removeFirst(1280)
        }
    }

    /// Plays one chunk of the model's 24 kHz PCM16 voice.
    func play(_ pcm: Data) {
        guard running, pcm.count >= 2 else { return }
        let frames = pcm.count / 2
        guard let buf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: AVAudioFrameCount(frames)) else { return }
        buf.frameLength = AVAudioFrameCount(frames)
        pcm.withUnsafeBytes { raw in
            let src = raw.bindMemory(to: Int16.self)
            let dst = buf.floatChannelData![0]
            for i in 0..<frames { dst[i] = Float(Int16(littleEndian: src[i])) / 32768 }
        }
        scheduled += 1
        lastPlayedAt = Date()
        player.scheduleBuffer(buf) { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.scheduled = max(0, self.scheduled - 1)
                self.lastPlayedAt = Date()
            }
        }
        if !player.isPlaying { player.play() }
    }

    /// The user started talking over the model: stop its voice at once.
    func interrupt() {
        player.stop()
        scheduled = 0
        if running { player.play() }
    }
}
