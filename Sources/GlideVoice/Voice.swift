import AVFoundation
import FluidAudio
import Foundation
import GlideCore

public enum VoiceError: Error {
    case notPrepared
    case noMicrophone
}

/// Speech in (Parakeet TDT: v2 for English, v3 for many languages) and speech out (Kokoro ANE v3), both on device via FluidAudio.
/// Not thread safe: call it from one place (the main thread).
public final class Voice {
    public var onLevel: ((Float) -> Void)?

    private var asr: AsrManager?
    private var sharp: (pipeline: CoherePipeline, models: CoherePipeline.LoadedModels)?  // guarded by lock: it loads while the quick model is in use
    public var isSharp: Bool { lock.withLock { sharp != nil } }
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
    private var patience = 0.7  // guarded by lock: how long a pause ends the thing being said, for the pause now running
    private var pauseTag = 0  // guarded by lock: goes up when a pause ends, so a late answer about it changes nothing
    private var speakingUntil = 0.0  // guarded by lock: while Glide talks the waiting microphone hears nothing, so Glide never answers itself

    public init() {}

    /// From FluidAudio's cache, downloading on first run. Safe to call twice.
    /// `english`: the English-only speech model, which mixes in no word of another language. If it cannot be fetched, the other one is used.
    /// Loads what is not loaded yet: the model that hears, and with `speaking` the voice that talks (left out, it saves its memory).
    public func prepare(english: Bool = true, speaking: Bool = true) async throws {
        async let models = asr == nil ? Voice.models(english: english) : nil
        if speaking, tts == nil {
            let kokoro = KokoroAneManager(version: .v3)
            try await kokoro.initialize()  // no prewarm: measured, it adds about 0.7 s here to save about 50 ms on the first reply
            tts = kokoro
        }
        if let models = try await models {
            let manager = AsrManager(config: .default)
            try await manager.loadModels(models)
            asr = manager
        }
    }

    /// The second, stronger speech model, fetched once from the speech library's own store. It writes the finished thing said, as
    /// clean text with no "um" and no false starts; the quick model keeps the live words and the pauses. Without it everything
    /// works as before, on the quick model alone.
    /// `best`: Cohere Transcribe 2.0 at full size (about 4.1 GB) in place of its Nano (about 590 MB). Measured on 120 Indian-accent
    /// recordings made faint, noisy and fast like a headset in call mode: 8.0% of words wrong against 16.3%, and whole sentences
    /// right 70 against 46. It takes about 0.8 s a clip against 0.2 s, which the app spends inside the speaker's own pause.
    public func prepareSharp(best: Bool = false) async throws {
        guard lock.withLock({ sharp == nil || isBestLoaded != best }) else { return }
        let repo: Repo = best ? .cohereTranscribe2Coreml : .cohereTranscribe2NanoCoreml
        let dir = Voice.store.appendingPathComponent(repo.folderName)
        if !FileManager.default.fileExists(atPath: dir.appendingPathComponent(ModelNames.CohereTranscribe.vocab).path) {
            try await ModelHub.download(repo, to: Voice.store)
        }
        let loaded = (CoherePipeline(), try await CoherePipeline.loadModels(encoderDir: dir, decoderDir: dir, vocabDir: dir, model: best ? .transcribe2 : .transcribe2Nano))
        lock.withLock {
            sharp = loaded
            isBestLoaded = best
        }
    }

    private static let store = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FluidAudio/Models")
    private var isBestLoaded = false  // guarded by lock
    /// The full-size stronger model is the one loaded.
    public var isBest: Bool { lock.withLock { sharp != nil && isBestLoaded } }
    /// The full-size model is already on this Mac, so choosing it downloads nothing.
    public static var hasBest: Bool {
        FileManager.default.fileExists(atPath: store.appendingPathComponent(Repo.cohereTranscribe2Coreml.folderName).appendingPathComponent(ModelNames.CohereTranscribe.vocab).path)
    }

    /// For measuring: another model of the quick one's family in its place (`GLIDE_QUICK=ultra Glide hear-check ...`).
    nonisolated(unsafe) public static var quick: AsrModelVersion?

    private static func models(english: Bool) async throws -> AsrModels {
        if let quick { return try await AsrModels.downloadAndLoad(version: quick) }
        if english, let m = try? await AsrModels.downloadAndLoad(version: .v2) { return m }
        return try await AsrModels.downloadAndLoad(version: .v3)
    }

    /// The answer to a `pause` question: end the thing being said after this many seconds of quiet. Ignored once that pause is over.
    public func end(after seconds: Double, pause tag: Int) {
        lock.withLock { if tag == pauseTag { patience = seconds } }
    }

    // MARK: Speech to text

    public func transcribe(_ raw: [Float], rate: Double) async throws -> String { try await hear(raw, rate: rate).text }

    /// What was said, and each word with the seconds into the clip at which it began and ended.
    /// `sharp`: the finished thing said, so the stronger model writes it when it is loaded (`clean`: without "um" and false starts).
    /// `unchecked`: the stronger model's words even where the quick one heard a different amount (for measuring that check).
    public func hear(_ raw: [Float], rate: Double, sharp wanted: Bool = false, clean: Bool = true, unchecked: Bool = false) async throws -> (text: String, words: [Word]) {
        var samples = try AudioConverter().resample(raw, from: rate)
        // Measured on 120 recordings made faint, noisy and fast like a headset in call mode: the stronger model got 60 whole
        // sentences right with this and 46 without. (GLIDE_LEVEL=0 leaves it out, for measuring.)
        if ProcessInfo.processInfo.environment["GLIDE_LEVEL"] != "0" { samples = Utterances.leveled(samples) }
        // Parakeet rejects clips under its minimum length; a quick tap is padded with silence instead of failing.
        let minimum = ASRConstants.minimumRequiredSamples(forSampleRate: 16_000)
        if samples.count < minimum { samples += [Float](repeating: 0, count: minimum - samples.count) }
        guard let asr else { throw VoiceError.notPrepared }
        var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
        let result = try await asr.transcribe(samples, decoderState: &state)
        // shortcut: one 35 s window of the stronger model; a longer thing said stays with the quick one. Use transcribeLong if that matters.
        if wanted, let sharp = lock.withLock({ self.sharp }), samples.count <= 35 * 16_000,
           let r = try? await sharp.pipeline.transcribe(audio: samples, models: sharp.models, language: .english, transcriptMode: clean ? .clean : .verbatim),
           let timings = r.tokenTimings, unchecked || Sentences.agree(quick: result.text, sharp: r.text) {
            return (r.text, buildWordTimings(from: timings).map { ($0.word, $0.startTime, $0.endTime) })
        }
        return (result.text, buildWordTimings(from: result.tokenTimings ?? []).map { ($0.word, $0.startTime, $0.endTime) })
    }

    /// Keeps the microphone open and hands back each thing said, cut where the speaker pauses, until `stopWaiting`.
    /// With `partial`, the thing being said is also handed over every 0.8 s while it is still going, from its start each time.
    /// With `pause`, it is handed over once a quarter second into each pause, with a tag: answer with `end(after:pause:)` to say
    /// how long that pause should be before it ends the thing being said (0.7 s if nobody answers).
    /// Nothing is transcribed or kept here: the caller decides what to do with each clip.
    public func startWaiting(partial: (([Float], Double) -> Void)? = nil, pause: (([Float], Double, Int) -> Void)? = nil,
                             _ onUtterance: @escaping ([Float], Double) -> Void) throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw VoiceError.noMicrophone }
        var cut = Utterances(), told = 0  // samples of the thing being said that were already handed on
        var asked = false  // the pause now running was already asked about
        func pauseOver() {
            asked = false
            lock.withLock {
                patience = 0.7
                pauseTag += 1
            }
        }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            guard let self, let channel = buffer.floatChannelData?[0] else { return }
            if self.lock.withLock({ CFAbsoluteTimeGetCurrent() < self.speakingUntil }) {
                told = 0
                return cut = Utterances()
            }
            let rate = buffer.format.sampleRate
            cut.patience = self.lock.withLock { self.patience }
            let clip = cut.feed(Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))), rate: rate)
            self.lock.withLock { self.meter = (self.meter.blocks + 1, cut.level, cut.room) }
            if let onLevel = self.onLevel {
                let level = min(1, max(0, (20 * log10(max(cut.level, 1e-7)) + 50) / 50))  // -50 dBFS..0 dBFS mapped to 0...1
                DispatchQueue.main.async { onLevel(level) }
            }
            if let clip { DispatchQueue.main.async { onUtterance(clip, rate) } }
            guard let sofar = cut.sofar else {
                if asked { pauseOver() }
                return told = 0
            }
            if asked, cut.quiet == 0 { pauseOver() }  // sound again
            if let pause, !asked, cut.quiet >= 0.25 {
                asked = true
                let tag = self.lock.withLock { self.pauseTag }
                DispatchQueue.main.async { pause(sofar, rate, tag) }
            }
            if let partial, sofar.count - told >= Int(rate * 0.8) {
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
    public func synthesize(_ text: String, voice: String? = nil) async throws -> URL {
        guard let tts else { throw VoiceError.notPrepared }
        let wav = try await tts.synthesize(text: text, voice: voice)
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
