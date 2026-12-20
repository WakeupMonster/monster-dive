import AVFoundation

/// Microphone in (16 kHz PCM16 for Gemini Live) and the model's voice out
/// (24 kHz PCM16), on one engine with Apple's echo cancellation so the model
/// never hears itself.
final class Audio {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!
    private let micFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    private var converter: AVAudioConverter?
    private var pending = Data()
    var onMic: ((Data) -> Void)?
    var onLevel: ((Float) -> Void)?
    private(set) var running = false
    private var scheduled = 0
    var speaking: Bool { scheduled > 0 }

    func start() throws {
        guard !running else { return }
        let input = engine.inputNode
        try? input.setVoiceProcessingEnabled(true)
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: outFormat)
        let inFormat = input.outputFormat(forBus: 0)
        converter = AVAudioConverter(from: inFormat, to: micFormat)
        input.installTap(onBus: 0, bufferSize: 1024, format: inFormat) { [weak self] buf, _ in
            self?.convert(buf)
        }
        engine.prepare()
        try engine.start()
        player.play()
        running = true
        Trace.log("audio_start", ["in_rate": inFormat.sampleRate, "in_channels": inFormat.channelCount])
    }

    func stop() {
        guard running else { return }
        engine.inputNode.removeTap(onBus: 0)
        player.stop()
        engine.stop()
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
            onMic?(pending.prefix(1280))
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
        player.scheduleBuffer(buf) { [weak self] in
            DispatchQueue.main.async { self?.scheduled = max(0, (self?.scheduled ?? 1) - 1) }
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
