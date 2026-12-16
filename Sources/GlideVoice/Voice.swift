import AVFoundation
import FluidAudio
import Foundation

public enum VoiceError: Error {
    case notPrepared
}

/// Speech in (Parakeet TDT v3) and speech out (Kokoro ANE v3), both on device via FluidAudio.
/// Not thread safe: call it from one place (the main thread).
public final class Voice {
    public var onLevel: ((Float) -> Void)?

    private var asr: AsrManager?
    private var tts: KokoroAneManager?
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var captured: [Float] = []  // mono, at the mic's native rate, guarded by lock
    private var captureRate: Double = 16_000
    private var player: AVAudioPlayer?
    private var speakGeneration = 0  // bumped by stopSpeaking so a speak still synthesizing never starts

    public init() {}

    /// Loads both models (from FluidAudio's cache, downloading on first run). Safe to call twice.
    public func prepare() async throws {
        if asr != nil, tts != nil { return }
        async let models = AsrModels.downloadAndLoad(version: .v3)
        let kokoro = KokoroAneManager(version: .v3)
        try await kokoro.initialize()  // no prewarm: measured, it adds about 0.7 s here to save about 50 ms on the first reply
        let manager = AsrManager(config: .default)
        try await manager.loadModels(try await models)
        asr = manager
        tts = kokoro
    }

    // MARK: Speech to text

    public func startListening() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        lock.withLock { captured.removeAll(keepingCapacity: true) }
        captureRate = format.sampleRate
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            guard let self, let channel = buffer.floatChannelData?[0] else { return }
            let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            self.lock.withLock { self.captured.append(contentsOf: samples) }
            guard let onLevel = self.onLevel, !samples.isEmpty else { return }
            let rms = (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
            let level = min(1, max(0, (20 * log10(max(rms, 1e-7)) + 50) / 50))  // -50 dBFS..0 dBFS mapped to 0...1
            DispatchQueue.main.async { onLevel(level) }
        }
        engine.prepare()
        try engine.start()
    }

    public func stopListening() async throws -> String {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        let raw = lock.withLock { captured }
        lock.withLock { captured.removeAll() }
        var samples = try AudioConverter().resample(raw, from: captureRate)
        // Parakeet rejects clips under its minimum length; a quick tap is padded with silence instead of failing.
        let minimum = ASRConstants.minimumRequiredSamples(forSampleRate: 16_000)
        if samples.count < minimum { samples += [Float](repeating: 0, count: minimum - samples.count) }
        guard let asr else { throw VoiceError.notPrepared }
        var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
        return try await asr.transcribe(samples, decoderState: &state).text
    }

    public func transcribe(file: URL) async throws -> String {
        guard let asr else { throw VoiceError.notPrepared }
        var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
        return try await asr.transcribe(file, decoderState: &state).text
    }

    // MARK: Text to speech

    /// 24 kHz mono 16-bit wav in the temp folder. shortcut: files are never deleted, the OS clears tmp; delete after playback if it ever matters.
    public func synthesize(_ text: String) async throws -> URL {
        guard let tts else { throw VoiceError.notPrepared }
        let wav = try await tts.synthesize(text: text)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("glide-\(UUID().uuidString).wav")
        try wav.write(to: url)
        return url
    }

    /// shortcut: synthesizes the whole text before playing (measured 50 to 120 ms per sentence in release, about 300 ms in debug); use synthesizeStreaming if replies get long.
    public func speak(_ text: String) async throws {
        stopSpeaking()
        let generation = speakGeneration
        let url = try await synthesize(text)
        guard generation == speakGeneration else { return }  // interrupted while synthesizing
        let player = try AVAudioPlayer(contentsOf: url)
        self.player = player
        player.play()
    }

    public func stopSpeaking() {
        speakGeneration += 1
        player?.stop()
        player = nil
    }
}
