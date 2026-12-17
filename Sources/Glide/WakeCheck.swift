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

/// The quick speech model against the stronger one. No microphone is used.
/// `Glide hear-check [voice ...]`: sentences holding the names Glide has misheard, spoken by made voices.
/// `Glide hear-check --files <list.tsv>`: recordings of real people, one per line as "<sound file><tab><what was said>", the file
/// beside the list. Word error rate: the words to change, drop or add to get from what was written to what was said, per 100 said.
func runHearCheck(_ args: [String]) -> Int32 {
    let voice = Voice()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        defer { done.signal() }
        func bare(_ s: String) -> [String] { s.lowercased().replacingOccurrences(of: "'", with: "").split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let edits: ([String], [String]) -> Int = Sentences.edits
        do {
            if let q = ProcessInfo.processInfo.environment["GLIDE_QUICK"] {
                Voice.quick = ["v2": .v2, "v3": .v3, "redux": .redux, "ultra": .ultra, "phonon2": .phonon2][q]
            }
            try await voice.prepare(speaking: args.first != "--files")
            try await voice.prepareSharp(best: ProcessInfo.processInfo.environment["GLIDE_SHARP"] == "2.0")  // the full-size model, to compare
            var clips: [(samples: [Float], rate: Double, said: String, by: String)] = []
            func load(_ url: URL, _ said: String, _ by: String) throws {
                let file = try AVAudioFile(forReading: url)
                guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { return }
                try file.read(into: buffer)
                clips.append((Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))), file.processingFormat.sampleRate, said, by))
            }
            if args.first == "--files", args.count > 1 {
                let list = URL(fileURLWithPath: args[1])
                for line in try String(contentsOf: list, encoding: .utf8).split(separator: "\n") {
                    let part = line.split(separator: "\t", maxSplits: 1).map(String.init)
                    if part.count == 2 { try? load(list.deletingLastPathComponent().appendingPathComponent(part[0]), part[1], "recordings") }
                }
            } else {
                let phrases = ["Go to the ChatGPT app.", "Open Stickies and write a note about the maths olympiad on the twentieth of December.",
                               "Go to claude dot ai and start a new chat.", "Open the Claude app and ask it to summarise this page.",
                               "Do the CPS test again and click as much as you can.", "Go to that Amazon tab and open my wishlist.",
                               "No, no, don't click on the website, go back.", "Close Calculator, Music, TextEdit and Stickies.",
                               "Um, so, open WhatsApp and, uh, message my mother that I will be late for the three p m meeting.",
                               "Search YouTube for MrBeast and play the latest video.", "Hey, just mute yourself, okay?", "Send it.",
                               "Open LM Studio and load the Qwen model.", "Scroll down, down, down."]
                for name in args.isEmpty ? ["af_heart", "bm_george"] : args {
                    for phrase in phrases { try load(try await voice.synthesize(phrase, voice: name), phrase, name) }
                }
            }
            for by in Array(Set(clips.map(\.by))).sorted() {
                // words wrong per model: the quick one, the stronger one clean, and the stronger one word for word
                var wrong = (quick: 0, clean: 0, verbatim: 0), total = 0, ms = (quick: 0.0, sharp: 0.0), seconds = 0.0, n = 0
                var alone = 0, fellBack = 0, either = 0, whole = (quick: 0, clean: 0, alone: 0)  // the stronger one unchecked; clips with every word right
                for c in clips where c.by == by {
                    let want = bare(c.said)
                    var t = CFAbsoluteTimeGetCurrent()
                    let quick = try await voice.hear(c.samples, rate: c.rate).text
                    ms.quick += (CFAbsoluteTimeGetCurrent() - t) * 1000
                    t = CFAbsoluteTimeGetCurrent()
                    let clean = try await voice.hear(c.samples, rate: c.rate, sharp: true).text
                    ms.sharp += (CFAbsoluteTimeGetCurrent() - t) * 1000
                    let verbatim = try await voice.hear(c.samples, rate: c.rate, sharp: true, clean: false).text
                    let unchecked = try await voice.hear(c.samples, rate: c.rate, sharp: true, unchecked: true).text
                    alone += edits(want, bare(unchecked))
                    if unchecked != clean { fellBack += 1 }
                    whole = (whole.quick + (bare(quick) == want ? 1 : 0), whole.clean + (bare(clean) == want ? 1 : 0), whole.alone + (bare(unchecked) == want ? 1 : 0))
                    if bare(quick) == want || bare(clean) == want { either += 1 }
                    wrong = (wrong.quick + edits(want, bare(quick)), wrong.clean + edits(want, bare(clean)), wrong.verbatim + edits(want, bare(verbatim)))
                    total += want.count
                    seconds += Double(c.samples.count) / c.rate
                    n += 1
                    if bare(quick) != bare(clean), n <= 400, ProcessInfo.processInfo.environment["GLIDE_BRIEF"] == nil { print("  said:  \(c.said)\n  quick: \(quick)\n  sharp: \(clean)") }
                }
                func rate(_ w: Int) -> String { String(format: "%.1f%%", 100 * Double(w) / Double(max(total, 1))) }
                print("\(by): \(n) clips, \(total) words. Word error rate: quick \(rate(wrong.quick)) | stronger, clean \(rate(wrong.clean)) | stronger, word for word \(rate(wrong.verbatim))")
                print("\(by): stronger without the check against the quick one \(rate(alone)), which the check replaced in \(fellBack) clips. Clips with every word right: quick \(whole.quick) | stronger \(whole.clean) | stronger unchecked \(whole.alone) | either of the two \(either) of \(n)")
                // the stronger pass runs the quick one first (its check against made-up words), so its time holds both
                print("\(by): per clip of \(String(format: "%.1f", seconds / Double(max(n, 1)))) s: quick \(Int(ms.quick / Double(max(n, 1)))) ms | stronger \(Int(ms.sharp / Double(max(n, 1)))) ms")
            }
        } catch {
            print("could not run: \(error)")
        }
    }
    done.wait()
    return 0
}
