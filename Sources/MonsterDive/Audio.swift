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

    /// Echo cancellation failed once on these devices: don't try again
    /// until the app restarts (each failed try costs about 0.35 s).
    private static var voiceProcessingFails: Bool {
        get { UserDefaults.standard.bool(forKey: "voiceProcessingFails") }
        set { UserDefaults.standard.set(newValue, forKey: "voiceProcessingFails") }
    }

    func start() throws {
        guard !running else { return }
        if Audio.voiceProcessingFails { try startEngine(voiceProcessing: false); return }
        do {
            try startEngine(voiceProcessing: true)
        } catch {
            Audio.voiceProcessingFails = true
            // Some microphone/speaker pairs (Bluetooth, aggregate or USB
            // devices) refuse voice processing: error -10875.
            Trace.log("audio_vp_failed", ["error": "\(error)"])
            teardown()
            try startEngine(voiceProcessing: false)
        }
    }

    /// Always a fresh engine: a failed start must not leave a tap or node behind.
    private func startEngine(voiceProcessing: Bool) throws {
        engine = AVAudioEngine()
        player = AVAudioPlayerNode()
        let input = engine.inputNode
        if voiceProcessing { try input.setVoiceProcessingEnabled(true) }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: outFormat)
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else {
            throw NSError(domain: "MonsterDive", code: 1, userInfo: [NSLocalizedDescriptionKey: "No microphone input found"])
        }
        converter = AVAudioConverter(from: inFormat, to: micFormat)
        input.installTap(onBus: 0, bufferSize: 1024, format: inFormat) { [weak self] buf, _ in
            self?.convert(buf)
        }
        engine.prepare()
        do { try engine.start() } catch { input.removeTap(onBus: 0); throw error }
        player.play()
        running = true
        echoCancelled = voiceProcessing
        Trace.log("audio_start", ["in_rate": inFormat.sampleRate, "in_channels": inFormat.channelCount,
                                  "echo_cancel": voiceProcessing])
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
