import AVFoundation
import Foundation

/// Zero-asset procedural Go audio synthesizer using native `AVAudioEngine`.
/// Generates realistic wooden stone-placement clacks, capture rattles, turn chimes,
/// and byo-yomi countdown ticks without bundling external audio files.
@MainActor
final class GoSoundEngine {
    enum PreviewSoundKind {
        case stonePlace
        case capture
        case gameStart
        case turnChime
        case byoyomiTick
    }

    static let shared = GoSoundEngine()

    private static let mutedKey = "openfoxgo.sound.muted"
    var isMuted: Bool {
        didSet {
            UserDefaults.standard.set(isMuted, forKey: Self.mutedKey)
        }
    }

    /// Master output volume in `[0.0, 1.0]`.
    var volume: Float = 0.72 {
        didSet {
            let clamped = max(0.0, min(1.0, volume))
            if clamped != volume {
                volume = clamped
                return
            }
            if isEngineAttached {
                engine.mainMixerNode.outputVolume = clamped
            }
        }
    }

    var stoneSoundEnabled: Bool = true
    var gameStartSoundEnabled: Bool = true
    var turnChimeEnabled: Bool = true
    var byoyomiTickEnabled: Bool = true
    var voiceCountdownEnabled: Bool = false

    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let speechSynthesizer = AVSpeechSynthesizer()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    private var isEngineAttached = false
    private var lastAnnouncedFinalPeriodRoomID: Int32?

    private var stoneBuffers: [AVAudioPCMBuffer] = []
    private var captureBuffer: AVAudioPCMBuffer?
    private var gameStartBuffer: AVAudioPCMBuffer?
    private var chimeBuffer: AVAudioPCMBuffer?
    private var tickNormalBuffer: AVAudioPCMBuffer?
    private var tickUrgentBuffer: AVAudioPCMBuffer?

    private init() {
        self.isMuted = UserDefaults.standard.bool(forKey: Self.mutedKey)
        prebuildBuffers()
    }

    func applyPreferences(
        isMuted: Bool,
        volume: Float,
        stoneSoundEnabled: Bool,
        gameStartSoundEnabled: Bool,
        turnChimeEnabled: Bool,
        byoyomiTickEnabled: Bool,
        voiceCountdownEnabled: Bool = false
    ) {
        self.isMuted = isMuted
        self.volume = max(0.0, min(1.0, volume))
        self.stoneSoundEnabled = stoneSoundEnabled
        self.gameStartSoundEnabled = gameStartSoundEnabled
        self.turnChimeEnabled = turnChimeEnabled
        self.byoyomiTickEnabled = byoyomiTickEnabled
        self.voiceCountdownEnabled = voiceCountdownEnabled
    }

    /// Pre-warms `AVAudioEngine` so the very first stone's 2ms clack transient
    /// is never clipped by CoreAudio output wake-up latency.
    func warmUp() {
        guard !isMuted else { return }
        _ = ensureEngineRunning()
    }

    func playStonePlace() {
        guard !isMuted, stoneSoundEnabled, !stoneBuffers.isEmpty else { return }
        let idx = Int.random(in: 0..<stoneBuffers.count)
        schedule(stoneBuffers[idx])
    }

    func playCapture() {
        guard !isMuted, stoneSoundEnabled, let captureBuffer else { return }
        schedule(captureBuffer)
    }

    /// Plays a warm ascending two-tone chime signaling that a Go match has begun.
    func playGameStart() {
        guard !isMuted, gameStartSoundEnabled, let gameStartBuffer else { return }
        schedule(gameStartBuffer)
    }

    func playTurnChime() {
        guard !isMuted, turnChimeEnabled, let chimeBuffer else { return }
        schedule(chimeBuffer)
    }

    func playByoyomiTick(secondsLeft: Int, remainingPeriods: Int? = nil, roomID: Int32? = nil) {
        guard !isMuted, secondsLeft > 0, secondsLeft <= 10 else { return }
        if byoyomiTickEnabled {
            if secondsLeft <= 3, let urgent = tickUrgentBuffer {
                schedule(urgent)
            } else if let normal = tickNormalBuffer {
                schedule(normal)
            }
        }
        if voiceCountdownEnabled {
            if let periods = remainingPeriods, periods == 1, secondsLeft == 10,
               roomID == nil || lastAnnouncedFinalPeriodRoomID != roomID {
                lastAnnouncedFinalPeriodRoomID = roomID
                speakChinese("最后一次读秒，十")
            } else {
                speakChinese(Self.chineseCountdownWord(secondsLeft))
            }
        }
    }

    func resetFinalPeriodVoiceFlag() {
        lastAnnouncedFinalPeriodRoomID = nil
    }

    private static func chineseCountdownWord(_ seconds: Int) -> String {
        switch seconds {
        case 10: return "十"
        case 9: return "九"
        case 8: return "八"
        case 7: return "七"
        case 6: return "六"
        case 5: return "五"
        case 4: return "四"
        case 3: return "三"
        case 2: return "二"
        case 1: return "一"
        default: return "\(seconds)"
        }
    }

    private func speakChinese(_ text: String) {
        guard !isMuted, Bundle.main.bundleURL.pathExtension == "app" else { return }
        if speechSynthesizer.isSpeaking {
            speechSynthesizer.stopSpeaking(at: .immediate)
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        utterance.volume = max(0.15, min(1.0, volume))
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.08
        speechSynthesizer.speak(utterance)
    }

    /// Plays a one-shot audition sound from the Settings panel (respects current volume; plays even if that category toggle is currently unchecked).
    func playPreview(_ kind: PreviewSoundKind) {
        guard !isMuted else { return }
        switch kind {
        case .stonePlace:
            guard !stoneBuffers.isEmpty else { return }
            schedule(stoneBuffers[Int.random(in: 0..<stoneBuffers.count)])
        case .capture:
            if let captureBuffer { schedule(captureBuffer) }
        case .gameStart:
            if let gameStartBuffer { schedule(gameStartBuffer) }
        case .turnChime:
            if let chimeBuffer { schedule(chimeBuffer) }
        case .byoyomiTick:
            if let normal = tickNormalBuffer { schedule(normal) }
        }
    }

    // MARK: - Playback

    private func ensureEngineRunning() -> Bool {
        if !isEngineAttached {
            engine.attach(playerNode)
            engine.connect(playerNode, to: engine.mainMixerNode, format: format)
            engine.mainMixerNode.outputVolume = volume
            isEngineAttached = true
        }
        if !engine.isRunning {
            do {
                try engine.start()
            } catch {
                return false
            }
        }
        if !playerNode.isPlaying {
            playerNode.play()
        }
        return true
    }

    private func schedule(_ buffer: AVAudioPCMBuffer) {
        guard ensureEngineRunning() else { return }
        playerNode.scheduleBuffer(buffer, at: nil, options: [], completionHandler: nil)
    }

    // MARK: - Procedural Sound Synthesis

    private func prebuildBuffers() {
        // 3 slightly detuned Kaya wood + slate clack variations for organic consecutive moves
        stoneBuffers = [
            makeStoneClackBuffer(pitchScale: 0.97),
            makeStoneClackBuffer(pitchScale: 1.00),
            makeStoneClackBuffer(pitchScale: 1.04),
        ].compactMap { $0 }

        captureBuffer = makeCaptureRattleBuffer()
        gameStartBuffer = makeGameStartBuffer()
        chimeBuffer = makeChimeBuffer()
        tickNormalBuffer = makeTickBuffer(freq: 920, duration: 0.045, gain: 0.28)
        tickUrgentBuffer = makeTickBuffer(freq: 1320, duration: 0.065, gain: 0.42)
    }

    private func makeStoneClackBuffer(pitchScale: Double) -> AVAudioPCMBuffer? {
        let sr = format.sampleRate
        let frames = AVAudioFrameCount(sr * 0.085)
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let ch = buf.floatChannelData?[0] else { return nil }
        buf.frameLength = frames

        var rng: UInt64 = UInt64(pitchScale * 100_000) ^ 0x9E37_79B9_7F4A_7C15
        func nextNoise() -> Double {
            rng ^= rng << 13
            rng ^= rng >> 7
            rng ^= rng << 17
            return (Double(rng % 2000) / 1000.0) - 1.0
        }

        for i in 0..<Int(frames) {
            let t = Double(i) / sr
            // Crisp slate-impact transient (1.8ms decay)
            let clickEnv = exp(-t / 0.0018)
            let click = (nextNoise() * 0.65 + sin(2 * .pi * 2450 * pitchScale * t) * 0.35) * clickEnv * 0.62

            // Warm hollow Kaya wood board resonance (14ms decay)
            let woodEnv = exp(-t / 0.014)
            let wood = (sin(2 * .pi * 410 * pitchScale * t) * 0.55
                + sin(2 * .pi * 890 * pitchScale * t) * 0.32
                + sin(2 * .pi * 1580 * pitchScale * t) * 0.18) * woodEnv * 0.48

            // Gentle low thump
            let thump = sin(2 * .pi * 165 * pitchScale * t) * exp(-t / 0.009) * 0.25

            let sample = max(-0.98, min(0.98, click + wood + thump))
            ch[i] = Float(sample)
        }
        return buf
    }

    private func makeCaptureRattleBuffer() -> AVAudioPCMBuffer? {
        let sr = format.sampleRate
        let frames = AVAudioFrameCount(sr * 0.14)
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let ch = buf.floatChannelData?[0] else { return nil }
        buf.frameLength = frames

        for i in 0..<Int(frames) {
            let t = Double(i) / sr
            var s = 0.0
            for (delay, freq, gain) in [(0.0, 2100.0, 0.38), (0.036, 2550.0, 0.30), (0.072, 1850.0, 0.22)] {
                if t >= delay {
                    let dt = t - delay
                    s += sin(2 * .pi * freq * dt) * exp(-dt / 0.009) * gain
                    s += sin(2 * .pi * (freq * 0.42) * dt) * exp(-dt / 0.013) * (gain * 0.55)
                }
            }
            ch[i] = Float(max(-0.95, min(0.95, s)))
        }
        return buf
    }

    private func makeGameStartBuffer() -> AVAudioPCMBuffer? {
        let sr = format.sampleRate
        let duration = 0.44
        let frames = AVAudioFrameCount(sr * duration)
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let ch = buf.floatChannelData?[0] else { return nil }
        buf.frameLength = frames

        // Crisp ascending bell/koto-like two-note interval (C5 -> G5 with gentle octave overtone)
        let notes: [(start: Double, freq: Double, decay: Double, gain: Double)] = [
            (0.00, 523.25, 0.11, 0.28),
            (0.00, 1046.50, 0.06, 0.10),
            (0.11, 783.99, 0.16, 0.30),
            (0.11, 1567.98, 0.08, 0.09),
        ]

        for i in 0..<Int(frames) {
            let t = Double(i) / sr
            var s = 0.0
            for note in notes where t >= note.start {
                let dt = t - note.start
                let attack = min(1.0, dt / 0.005)
                let env = attack * exp(-dt / note.decay)
                s += sin(2 * .pi * note.freq * dt) * env * note.gain
            }
            ch[i] = Float(max(-0.95, min(0.95, s)))
        }
        return buf
    }

    private func makeChimeBuffer() -> AVAudioPCMBuffer? {
        let sr = format.sampleRate
        let frames = AVAudioFrameCount(sr * 0.16)
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let ch = buf.floatChannelData?[0] else { return nil }
        buf.frameLength = frames

        for i in 0..<Int(frames) {
            let t = Double(i) / sr
            let attack = min(1.0, t / 0.004)
            let env = attack * exp(-t / 0.055)
            let s = (sin(2 * .pi * 660 * t) * 0.5 + sin(2 * .pi * 990 * t) * 0.25) * env * 0.32
            ch[i] = Float(s)
        }
        return buf
    }

    private func makeTickBuffer(freq: Double, duration: Double, gain: Double) -> AVAudioPCMBuffer? {
        let sr = format.sampleRate
        let frames = AVAudioFrameCount(sr * duration)
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let ch = buf.floatChannelData?[0] else { return nil }
        buf.frameLength = frames

        for i in 0..<Int(frames) {
            let t = Double(i) / sr
            let env = exp(-t / (duration * 0.28))
            let s = sin(2 * .pi * freq * t) * env * gain
            ch[i] = Float(s)
        }
        return buf
    }
}
