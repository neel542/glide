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
