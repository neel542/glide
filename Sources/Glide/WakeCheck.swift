import AVFoundation
import GlideCore
import GlideVoice

/// Says a name out loud to itself (no microphone, no speaker) and checks that the waiting path would catch it:
/// the cutter, the speech model's spelling of the name, and the name match. Run it before relying on a new name.
func runWakeCheck(_ name: String) -> Int32 {
    let voice = Voice()
    let done = DispatchSemaphore(value: 0)
    var misses = 0
    Task.detached {
        defer { done.signal() }
        do {
            try await voice.prepare()
            for (phrase, isName) in [("\(name), open the calculator.", true), ("Hey \(name), what time is it?", true), ("\(name).", true), ("Please open the calculator.", false)] {
                let file = try AVAudioFile(forReading: try await voice.synthesize(phrase))
                guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { continue }
                try file.read(into: buffer)
                let rate = file.processingFormat.sampleRate
                let quiet = [Float](repeating: 0, count: Int(rate))
                let samples = quiet + Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))) + quiet
                var cut = Utterances(), heard = ""
                for start in stride(from: 0, to: samples.count, by: 1024) {
                    if let clip = cut.feed(Array(samples[start..<min(start + 1024, samples.count)]), rate: rate) {
                        heard += try await voice.transcribe(clip, rate: rate) + " "
                    }
                }
                let request = Wake.command(in: heard, name: name)
                if (request != nil) != isName { misses += 1 }
                print((request != nil) == isName ? "ok  " : "MISS", "said: \(phrase) | heard: \(heard.trimmingCharacters(in: .whitespaces)) | request: \(request ?? "(not the name)")")
            }
        } catch {
            print("could not run: \(error)")
            misses += 1
        }
    }
    done.wait()
    return misses == 0 ? 0 : 1
}

/// Says a request to itself (no microphone, no speaker) the way a session hears it, a little more of it every 0.8 s,
/// and reports when Glide could have started. Run it to see that a first easy sentence starts before the speaking ends,
/// and that a longer instruction is kept whole.
func runSessionCheck() -> Int32 {
    let voice = Voice()
    let done = DispatchSemaphore(value: 0)
    var misses = 0
    Task.detached {
        defer { done.signal() }
        do {
            try await voice.prepare()
            for (phrase, early) in [("Open Calculator. Then tell me what the newest email in my inbox says and who sent it.", true),
                                    ("Open four new browser windows side by side. The first one is for the news and the second one is for the weather.", false)] {
                let file = try AVAudioFile(forReading: try await voice.synthesize(phrase))
                guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { continue }
                try file.read(into: buffer)
                let rate = file.processingFormat.sampleRate
                let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
                var started: (text: String, end: Double, at: Double)?, slowest = 0.0
                for end in stride(from: Int(rate * 0.8), to: samples.count, by: Int(rate * 0.8)) {
                    let t = CFAbsoluteTimeGetCurrent()
                    let heard = try await voice.hear(Array(samples[..<end]), rate: rate)
                    slowest = max(slowest, CFAbsoluteTimeGetCurrent() - t)
                    if started == nil, let first = Sentences.ready(heard.words, after: 0).first, Pilot.needsNoThought(first.text) {
                        started = (first.text, first.end, Double(end) / rate)
                    }
                }
                let whole = try await voice.hear(samples, rate: rate)
                let rest = started.map { Sentences.text(whole.words, after: $0.end) } ?? whole.text
                let ok = (started != nil) == early && !rest.isEmpty && (started == nil || !rest.contains(started!.text))
                if !ok { misses += 1 }
                print(ok ? "ok  " : "MISS", String(format: "spoken for %.1f s | started at %@ | slowest look %.0f ms", Double(samples.count) / rate,
                                                 started.map { String(format: "%.1f s: %@", $0.at, $0.text) } ?? "the end", slowest * 1000))
                print("     heard whole: \(whole.text)\n     left for the end: \(rest)")
            }
        } catch {
            print("could not run: \(error)")
            misses += 1
        }
    }
    done.wait()
    return misses == 0 ? 0 : 1
}

/// How the speech model writes a clip that stops mid-sentence, and one that stops at the end. The pause that ends a request
/// is kept short only after words that read as finished, so this is the measure of that rule: each sentence is cut after every
/// word, a quarter second of quiet is added as in a real pause, and the words so far are judged.
/// Also compares the two speech models word for word, with `voice` if one is named (for example hm_omega).
func runPauseCheck(english: Bool, voice name: String?) -> Int32 {
    let voice = Voice()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        defer { done.signal() }
        do {
            try await voice.prepare(english: english)
            var early = 0, cuts = 0, ended = 0, wrong = 0, total = 0
            let phrases = ["Open four new browser windows and put the news in the first one.", "Search for Minecraft videos and play the first one.",
                           "Go to my YouTube channel and show me the last thirty videos.", "Close this tab and go back to the search results.",
                           "Click on the first video in the list.", "Open Chrome.", "Scroll down.", "What is on this page?",
                           "Go to amazon helper demo dot com.", "Type hello into the search box and press return."]
            for phrase in phrases {
                let file = try AVAudioFile(forReading: try await voice.synthesize(phrase, voice: name))
                guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { continue }
                try file.read(into: buffer)
                let rate = file.processingFormat.sampleRate
                let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
                let whole = try await voice.hear(samples, rate: rate)
                let hush = [Float](repeating: 0, count: Int(rate * 0.25))
                if Sentences.finished(whole.text) { ended += 1 }
                func bare(_ s: String) -> [String] { s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }
                let want = bare(phrase), got = bare(whole.text)
                total += want.count
                wrong += want.count - want.filter { got.contains($0) }.count
                for w in whole.words.dropLast() {
                    let part = try await voice.hear(Array(samples[..<min(samples.count, Int(w.end * rate))]) + hush, rate: rate)
                    cuts += 1
                    if Sentences.finished(part.text) { early += 1 }
                }
                print("  \(whole.text)")
            }
            print("\(english ? "English model" : "Many-language model")\(name.map { ", voice " + $0 } ?? ""): words missed \(wrong) of \(total) | whole sentences left open \(phrases.count - ended) of \(phrases.count) | cut mid-sentence and left open \(cuts - early) of \(cuts)")
        } catch {
            print("could not run: \(error)")
        }
    }
    done.wait()
    return 0
}
