import AVFoundation
import FluidAudio
import Foundation
import GlideCore

public enum VoiceError: Error {
    case notPrepared
    case noMicrophone
}

/// Speech in (Parakeet TDT v3) and speech out (Kokoro ANE v3), both on device via FluidAudio.
/// Not thread safe: call it from one place (the main thread).
public final class Voice {
    public var onLevel: ((Float) -> Void)?

    private var asr: AsrManager?
    private var tts: KokoroAneManager?
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var player: AVAudioPlayer?
    private var speakGeneration = 0  // bumped by stopSpeaking so a speak still synthesizing never starts
    private var meter: (blocks: Int, level: Float, room: Float) = (0, 0, 0)  // guarded by lock
    /// For checks: is the waiting microphone running, how many blocks of sound has it delivered, how loud are the last one and the room.
    /// Numbers only: no sound is kept.
    public var waiting: (running: Bool, blocks: Int, level: Float, room: Float) {
        let m = lock.withLock { meter }
        return (engine.isRunning, m.blocks, m.level, m.room)
    }
    private var speakingUntil = 0.0  // guarded by lock: while Glide talks the waiting microphone hears nothing, so Glide never answers itself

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

    public func transcribe(_ raw: [Float], rate: Double) async throws -> String { try await hear(raw, rate: rate).text }

    /// What was said, and each word with the seconds into the clip at which it began and ended.
    public func hear(_ raw: [Float], rate: Double) async throws -> (text: String, words: [Word]) {
        var samples = try AudioConverter().resample(raw, from: rate)
        // Parakeet rejects clips under its minimum length; a quick tap is padded with silence instead of failing.
        let minimum = ASRConstants.minimumRequiredSamples(forSampleRate: 16_000)
        if samples.count < minimum { samples += [Float](repeating: 0, count: minimum - samples.count) }
        guard let asr else { throw VoiceError.notPrepared }
        var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
        let result = try await asr.transcribe(samples, decoderState: &state)
        return (result.text, buildWordTimings(from: result.tokenTimings ?? []).map { ($0.word, $0.startTime, $0.endTime) })
    }

    /// Keeps the microphone open and hands back each thing said, cut where the speaker pauses, until `stopWaiting`.
    /// With `partial`, the thing being said is also handed over every 0.8 s while it is still going, from its start each time.
    /// Nothing is transcribed or kept here: the caller decides what to do with each clip.
    public func startWaiting(partial: (([Float], Double) -> Void)? = nil, _ onUtterance: @escaping ([Float], Double) -> Void) throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw VoiceError.noMicrophone }
        var cut = Utterances(), told = 0  // samples of the thing being said that were already handed on
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            guard let self, let channel = buffer.floatChannelData?[0] else { return }
            if self.lock.withLock({ CFAbsoluteTimeGetCurrent() < self.speakingUntil }) {
                told = 0
                return cut = Utterances()
            }
            let rate = buffer.format.sampleRate
            let clip = cut.feed(Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))), rate: rate)
            self.lock.withLock { self.meter = (self.meter.blocks + 1, cut.level, cut.room) }
            if let onLevel = self.onLevel {
                let level = min(1, max(0, (20 * log10(max(cut.level, 1e-7)) + 50) / 50))  // -50 dBFS..0 dBFS mapped to 0...1
                DispatchQueue.main.async { onLevel(level) }
            }
            if let clip { DispatchQueue.main.async { onUtterance(clip, rate) } }
            guard let partial, let sofar = cut.sofar else { return told = 0 }
            if sofar.count - told >= Int(rate * 0.8) {
                told = sofar.count
                DispatchQueue.main.async { partial(sofar, rate) }
            }
        }
        engine.prepare()
        try engine.start()
    }

    public func stopWaiting() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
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
        lock.withLock { speakingUntil = CFAbsoluteTimeGetCurrent() + player.duration + 0.4 }
    }

    public func stopSpeaking() {
        speakGeneration += 1
        lock.withLock { speakingUntil = 0 }
        player?.stop()
        player = nil
    }
}
