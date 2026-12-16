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
