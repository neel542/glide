import Foundation

/// Takes one request to the cheapest thing that can do it: a saved recipe, then the local model, then Claude.
/// Everything here runs on one work queue, except `poll`, which the socket thread calls.
public final class Pilot {
    public enum State { case idle, thinkingLocal, thinkingClaude, acting, stopped }

    public let agent: Agent
    public let brain: Brain
    public let recipes: Recipes
    let log: Log
    /// Where finished requests are kept for the Activity list. A test copy keeps none.
    public var history: History?
    public var onState: ((State, String) -> Void)?
    public var onSteps: (([String], Int) -> Void)?
    /// A task ended well. For the overlay's finish mark.
    /// A task ended well. True when it earned a celebration: the person asked for one, or it was more than a minute of work.
    public var onDone: ((Bool) -> Void)?
    /// Called with the settings when a request changed them ("change the model to Claude"), so the app can save them.
    public var onConfig: ((Config) -> Void)?
    /// Words heard in a session were taken as not said to Glide, and nothing was done with them.
    public var onSkipped: (() -> Void)?
    /// Shows and speaks a line to the user.
    public var say: ((String) -> Void)?
    /// The person's own Claude API key, if they gave one. A test copy answers nil, so it can never spend their money.
    public var apiKey: () -> String? = { Claude.key() }

    public private(set) var request = ""  // the task in hand, in the user's words: what the planner works from and a recipe trigger is matched to
    private var trail: [[String: Any]] = []  // steps that worked for this request, what a recipe is made from
    private var failed: [String] = []  // steps that did not, told to the planner so it reaches the goal another way instead of trying the same thing
    private var question: String?
    private var heard = ""  // the request as it arrived, for the Activity list
    private var began = 0.0  // when the request in hand arrived; 0 once its line is written
    private var via = ""  // what answered it: instant, a recipe, this Mac, Claude
    private var tokens = (0, 0)  // what Claude used on the API key for it
    private var talk: [(asked: String, said: String, at: Double)] = []  // the last few exchanges, so "close it" or "yes, that one" means something
    private var typed: (text: String, at: Double, label: String)?  // the last message Glide typed for the person: "write it here too", "send the message"
    private var arrow = 0.0  // when an arrow key was last pressed for a spoken "left" or "down"
    /// Arrow keys are being said one after another (a game, a list), so a bare "right" is the key and not a word of agreement.
    public var steering: Bool { CFAbsoluteTimeGetCurrent() - arrow < 15 }
    private let lock = NSLock()
    private var pending: [String: Any]?
    private var replaced: String?  // a task Claude Code was given and the person then replaced: its late steps are refused
    private var sawKept = false  // a round of this task read an app the settings keep on this Mac, so what was done stays here too
    private var lastPoll = 0.0
    private var asked = 0
    private var spoken = false
    private var unsure = false  // the words came from an open microphone and may not be for Glide: the planner says, before anything shows

    public init(agent: Agent, brain: Brain, recipes: Recipes, log: Log) {
        self.agent = agent
        self.brain = brain
        self.recipes = recipes
        self.log = log
        agent.review = { [unowned self] request, host in
            let fits = self.brain.fits(request: request, host: host)
            self.log.write(["do": "second_look", "fits": fits])
            return fits
        }
        agent.locate = { [unowned self] target in
            let shot = try Shot.main()
            let at = try self.brain.locate(target, png: shot.png)
            return CGPoint(x: at.x * shot.size.width, y: at.y * shot.size.height)
        }
    }

    public var config: Config {
        get { agent.config }
        set {
            agent.config = newValue
            brain.config = newValue
        }
    }

    /// Claude Code with the Glide plugin asks for work twice a second while it is open.
    /// Whether the connected AI's own command is on this Mac: Claude Code's, and the one inside the ChatGPT app.
    public var codeFound: () -> Bool = { Claude.code != nil }
    public var chatgptFound: () -> Bool = { ChatGPT.code != nil }
    /// The connected AI, as the key `Brain.plan` takes: the one the person picked, when its command is here.
    private var connected: String? {
        switch config.connect {
        case "claude": codeFound() ? Brain.onPlan : nil
        case "chatgpt": chatgptFound() ? Brain.onChatGPT : nil
        default: nil
        }
    }
    /// Whether anything beyond this Mac can be asked: the connected AI, a Claude Code session that is listening, or the person's API key.
    private var reachable: Bool { claudeConnected || connected != nil || apiKey() != nil }

    public var claudeConnected: Bool {
        lock.lock()
        defer { lock.unlock() }
        return CFAbsoluteTimeGetCurrent() - lastPoll < 5
    }

    /// Hands a waiting request to Claude, once.
    public func poll() -> [String: Any] {
        lock.lock()
        defer { lock.unlock() }
        lastPoll = CFAbsoluteTimeGetCurrent()
        defer { pending = nil }
        return pending ?? ["status": "none"]
    }

    private func finish(_ state: State, _ status: String, _ text: String) -> [String: Any] {
        if status == "cancelled" {  // stopped or replaced by the person: it ends without a word, and what they asked for next is what shows
            agent.cancelled = false
            record(status, "")
            return ["status": status, "say": ""]
        }
        onState?(state, text)
        if status == "done" { onDone?(request.contains(#/(?i)confetti|celebrat/#) || (began > 0 && CFAbsoluteTimeGetCurrent() - began >= 60)) }
        if !text.isEmpty { say?(text) }
        record(status, text)
        return ["status": status, "say": text]
    }

    /// Glide's own thinking, told or changed with no model asked. Asking for Claude or ChatGPT means all of it goes there,
    /// so the next answer is that one's and its speed can be felt; "hybrid" puts this Mac first again.
    private func think(_ what: Thinks) -> [String: Any] {
        var c = config
        switch what {
        case .tell: break
        case .local: c.brain = "local"
        case .hybrid: c.brain = "auto"
        case .claude:
            guard codeFound() || claudeConnected || apiKey() != nil else { return finish(.stopped, "error", "Claude is not set up on this Mac. Install Claude Code and sign in, or add a Claude API key from Glide's menu.") }
            (c.connect, c.brain) = ("claude", "connected")
        case .chatgpt:
            guard chatgptFound() else { return finish(.stopped, "error", "ChatGPT is not set up on this Mac. Install the ChatGPT app and sign in.") }
            (c.connect, c.brain) = ("chatgpt", "connected")
        }
        if what != .tell {
            config = c
            onConfig?(c)
            log.write(["do": "thinks", "mode": c.brain, "with": c.connect])
        }
        via = "Instant"
        let ai = c.connect == "chatgpt" ? "ChatGPT" : c.connect == "claude" || claudeConnected || apiKey() != nil ? "Claude" : ""
        let mac = c.plannerModel.isEmpty ? "the model in LM Studio" : c.plannerModel
        switch c.brain {
        case "local": return finish(.idle, "done", "This Mac only: \(mac).")
        case "connected" where !ai.isEmpty: return finish(.idle, "done", "\(ai) does all the thinking now.")
        default: return finish(.idle, "done", ai.isEmpty ? "This Mac: \(mac). No connected AI is picked." : "Hybrid: \(mac) on this Mac first, then \(ai) for the hard tasks.")
        }
    }

    /// Writes the request in hand to the Activity list, once, and remembers the exchange for a follow-up.
    private func record(_ status: String, _ text: String) {
        guard began > 0 else { return }
        let now = CFAbsoluteTimeGetCurrent()
        var e: [String: Any] = ["asked": heard, "said": text, "status": status, "by": via, "ms": Int((now - began) * 1000),
                                "steps": trail.map { Pilot.describe($0, label: $0["label"] as? String) } + failed]
        if tokens != (0, 0), via == "Claude, on your key", let p = Claude.prices[config.claudeModel] { e["usd"] = (Double(tokens.0) * p.in + Double(tokens.1) * p.out) / 1_000_000 }
        history?.add(e)
        talk = Array((talk + [(heard, text, now)]).suffix(8))
        began = 0
    }

    /// What the person asked Glide to remember ("remember that Mummy is Asha on WhatsApp"): a line each, in a file they can open and edit.
    public var memory: URL? { didSet { brain.remembered = memory.flatMap { try? String(contentsOf: $0, encoding: .utf8) }?.split(separator: "\n").map(String.init) ?? [] } }

    /// The thing to remember, when that is what the words ask; an empty one for "forget everything you remember".
    static func toRemember(_ request: String) -> String? {
        let t = request.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if t.wholeMatch(of: #/(?i)forget (everything|all|what) (you remember|i told you|i asked you to remember|you know about me)/#) != nil { return "" }
        return t.wholeMatch(of: #/(?i)(?:please )?remember (?:that|this:?) (.{3,200})/#).map { String($0.1) }
    }

    private func remember(_ fact: String, in memory: URL) -> [String: Any] {
        brain.remembered = fact.isEmpty ? [] : Array((brain.remembered + [fact]).suffix(20))  // the oldest goes when there are more than twenty
        try? brain.remembered.joined(separator: "\n").write(to: memory, atomically: true, encoding: .utf8)
        via = "Instant"
        return finish(.idle, "done", fact.isEmpty ? "Forgotten." : "I will remember that.")
    }

    /// A question is answered from the page's own words, so it is given more of a long page than a task is.
    static func isQuestion(_ request: String) -> Bool {
        let t = request.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return t.hasSuffix("?") || t.firstMatch(of: #/^(what|who|whose|when|where|why|how|which|is|are|does|do|did|tell me|read|summari[sz]e|explain|describe)\b/#) != nil
    }

    /// A step's failure, said to the person: what Glide is stuck on, without the note that was meant for the planner.
    static func plain(_ why: String) -> String {
        let w = why.replacingOccurrences(of: "; read the screen again", with: "")
        return w.hasSuffix(".") ? w : "I got stuck here: \(w). Say it another way, or point at it and say \"this\"."
    }

    /// The last few exchanges of the past ten minutes, for the local planner.
    private func recent() -> [String] {
        let now = CFAbsoluteTimeGetCurrent()
        var lines = talk.filter { now - $0.at < 600 }.flatMap { ["User: \($0.asked)", "You: \($0.said)"] }
        // what was dictated stays at hand: "write it here too", "send the message" and a second paragraph all lean on it
        if let typed, now - typed.at < 600 {
            lines.append("(The last message you typed for the user: \"\(typed.text.prefix(2000))\". If they ask for the message again, it is this one.)")
        }
        return lines
    }

    /// "stop", "cancel", "never mind", "wait": said while Glide works, it ends the task and asks for nothing new.
    /// ("Wait." went to the planner on 16 Dec 2026, which did nothing and said nothing: it read as not being heard.)
    public static func isStop(_ request: String) -> Bool {
        let t = request.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return t.wholeMatch(of: #/(please )?(no,? )*(stop|cancel|never ?mind|forget it|abort|wait|hold on|hang on|one (second|sec|moment|minute))( (that|this|it|the task|this task|a second|a sec|a moment|a minute))?|get rid of this task/#) != nil
    }

    /// Ends the task in hand before its next step. Safe from any thread.
    public func cancel() { agent.cancelled = true }

    /// After "stop", the next thing said is a new request, not the answer to a question Glide had asked.
    public func forgetQuestion() { question = nil }

    static func describe(_ a: [String: Any], label: String? = nil) -> String {
        switch a["do"] as? String {
        case "click": return "click \(label ?? a["target"] as? String ?? a["id"] as? String ?? "")"
        case "burst": return "click \(label ?? a["id"] as? String ?? "") \(a["times"] as? String ?? "many") times"
        case "type": return "type \"\(a["text"] as? String ?? "")\"" + (label.map { " in \($0)" } ?? "")
        case "add": return "add \"\(a["text"] as? String ?? "")\"" + (label.map { " to \($0)" } ?? "")
        case "key": return "press \(a["keys"] as? String ?? "")"
        case "open_url": return "open \(URL(string: a["url"] as? String ?? "")?.host ?? "link")"
        case "open_tiled": return "open \(Agent.urls(a["urls"] as? String ?? "").count) pages side by side"
        case "open_app": return "open \(a["name"] as? String ?? "")"
        case "paste": return "paste \"\(a["text"] as? String ?? "")\""
        case "window": return "window: \((a["to"] as? String ?? "").replacingOccurrences(of: "_", with: " "))"
        case "close_tab": return "close the tab \(label ?? a["id"] as? String ?? "")"
        case "note": return "note: \(a["text"] as? String ?? "")"
        case "look": return "look at the screen"
        case "point": return "point at \(label ?? a["text"] as? String ?? "")"
        case "circle": return "circle \(label ?? "it")"
        case "screenshot": return "save a screenshot"
        case "wait_for": return "wait for \(a["what"] as? String ?? "the app")"
        case "ask_user": return "ask you"
        default: return a["do"] as? String ?? "?"
        }
    }

    /// Dictation goes on where it stopped. More words for the box Glide last typed in are sent by the planner as "type", which wipes
    /// the box (17 Dec 2026: three parts of one message, each typed over the last). They become "add", which puts them after what
    /// the box holds, as any dictation does. Not when the person asked for the text to be changed, and not when the planner typed
    /// the earlier message again with the new words in it.
    /// The local model starts its plan over each round: "open cpstest.org" again, a new window again (18 Dec 2026: one click test left
    /// 13 tabs and 3 windows, and its clicks missed because each open changed the page under them). A site this request opened and
    /// that is showing now is not opened again, a new window or tab is not made twice, and a new window asked for after its page
    /// comes first, so the page opens in it. Returns what is left and what was dropped.
    public static func once(_ actions: [[String: Any]], done: [[String: Any]], showing: String?) -> (actions: [[String: Any]], dropped: [String]) {
        func site(_ host: String?) -> String? { host.map { $0.lowercased().hasPrefix("www.") ? String($0.lowercased().dropFirst(4)) : $0.lowercased() } }
        func url(_ a: [String: Any]) -> String? { a["do"] as? String == "open_url" ? site((a["url"] as? String).flatMap(URL.init(string:))?.host) : nil }
        func newOne(_ a: [String: Any]) -> String? {
            guard a["do"] as? String == "key", let k = Keys.parse(a["keys"] as? String ?? "") else { return nil }
            return ["cmd+n", "cmd+t"].first { Keys.parse($0).map { $0.code == k.code && $0.flags == k.flags } == true }
        }
        var out = actions, dropped: [String] = []
        if let i = out.firstIndex(where: { url($0) != nil }), i + 1 < out.count, newOne(out[i + 1]) == "cmd+n" { out.swapAt(i, i + 1) }
        let opened = Set(done.compactMap(url)), pressed = Set(done.compactMap(newOne)), here = site(showing)
        out.removeAll { a in
            if let s = url(a), opened.contains(s), s == here { dropped.append("open \(s)"); return true }
            if let k = newOne(a), pressed.contains(k) { dropped.append("press \(k)"); return true }
            return false
        }
        return (out, dropped)
    }

    public static func goesOn(_ actions: [[String: Any]], after typed: (text: String, label: String)?, request: String, label: (String) -> String?) -> [[String: Any]] {
        guard let typed, request.firstMatch(of: #/(?i)\b(instead|replace|rewrite|reword|rephrase|change|shorter|longer|format|fix|correct|clear|delete|remove|erase|start over|again|translate|back)\b/#) == nil else { return actions }
        return actions.map { a in
            guard a["do"] as? String == "type", let text = a["text"] as? String, let id = a["id"] as? String, label(id) == typed.label,
                  !text.contains(typed.text.prefix(30)) else { return a }
            return a.merging(["do": "add"]) { $1 }
        }
    }

    /// What Glide did, said from the steps that ran. The planner writes its line before anything happens, and it has claimed what
    /// was not done ("Closed the tab." over a click on New tab, 17 Dec 2026), so once a step has changed something its line is not
    /// the reply. Nil when nothing was changed (an answer, a summary, something pointed at): then the planner's words stand.
    /// `read`: the line came from a plan with no steps, written after the earlier ones ran and the screen was read again, so it
    /// is an answer and stays (18 Dec 2026: Claude read the top story off Hacker News and the reply said only "Opened news.ycombinator.com.").
    static func account(_ trail: [[String: Any]], said: String, read: Bool = false) -> String? {
        let reads: Set = ["note", "look", "point", "circle", "wait_for", "ignore", "ask_user"]
        let past = ["click": "clicked", "type": "typed", "add": "added", "press": "pressed", "open": "opened", "paste": "pasted",
                    "close": "closed", "save": "saved", "window:": "changed the window:"]
        let told = trail.filter { !reads.contains($0["do"] as? String ?? "") }.map { (a: [String: Any]) -> String in
            var b = a
            if let t = b["text"] as? String, t.count > 40 { b["text"] = String(t.prefix(40)) + "…" }
            if let n = b["times"] as? Int { b["times"] = String(n) }
            let label = b["label"] as? String ?? ""
            let line = describe(b, label: label.isEmpty ? "it" : label), verb = String(line.prefix { $0 != " " })
            return (past[verb] ?? verb) + line.dropFirst(verb.count)
        }
        guard let last = told.last else { return nil }
        var line = told.count <= 3 ? told.joined(separator: ", then ") : "\(told.count) steps, the last: \(last)"
        line = line.prefix(1).uppercased() + line.dropFirst() + "."
        // what was noted or looked at was for an answer, and the planner's line carries it: it stays, with what was done after it
        let answered = (read || trail.contains { ["note", "look"].contains($0["do"] as? String ?? "") }) && !said.isEmpty
        return answered ? "\(said) (\(line))" : line
    }

    /// Runs actions with live progress, and remembers the ones that worked.
    private func run(_ actions: [[String: Any]]) -> [String: Any] {
        let lines = actions.map { a in Pilot.describe(a, label: (a["id"] as? String).flatMap { agent.screen.elements[$0]?.label }) }
        var n = 0
        onSteps?(lines, 0)
        agent.onResult = { [weak self] _ in
            n += 1
            self?.onSteps?(lines, n)
        }
        let r = agent.run(actions)
        for (a, res) in zip(actions, r["results"] as? [[String: Any]] ?? []) {
            switch res["status"] as? String {
            case "ok": trail.append(a.merging(res) { _, new in new })
            case "error":
                var shown = a  // text the rules would question stays out of what is kept, as it does for a step that worked
                if let t = a["text"] as? String, Guard.type(text: t, role: "textarea", secure: false) != .allow { shown["text"] = "[withheld]" }
                failed.append("FAILED: \(Pilot.describe(shown)) (\(res["detail"] as? String ?? "it did not work"))")
            default: break
            }
        }
        return r
    }

    private func detail(_ r: [String: Any]) -> String {
        (r["results"] as? [[String: Any]])?.last?["detail"] as? String ?? ""
    }

    /// The line to end on when a step failed for a reason only the person can change: Accessibility off, or a screenshot with Screen Recording off.
    /// No plan gets round that, and a model left to try says it worked when it did not (seen: it pressed cmd+shift+3, which reaches no app, and reported a saved screenshot).
    static func needsPerson(_ r: [String: Any]) -> String? {
        let last = (r["results"] as? [[String: Any]])?.last, why = last?["detail"] as? String ?? ""
        return why.contains("Accessibility is off") || (last?["do"] as? String == "screenshot" && why.contains("is off for Glide")) ? why : nil
    }

    /// A spoken answer to the question before a risky step: true for a yes, false for a no, nil for words that are neither.
    public static func answer(_ text: String) -> Bool? {
        let words = text.lowercased().split { !$0.isLetter && $0 != "'" }.map(String.init)
        guard let first = words.first else { return nil }
        if ["no", "nope", "nah", "don't", "dont", "stop", "cancel", "wait", "never", "hold"].contains(first) || words.prefix(3).contains("not") { return false }
        let strong: Set = ["yes", "yeah", "yep", "yup", "sure", "ok", "okay", "go", "do", "send", "post", "delete", "run", "submit", "confirm", "confirmed", "fine", "right", "correct",
                           "indeed", "definitely", "absolutely", "always", "allow"]
        let soft: Set = ["ahead", "it", "that", "this", "now", "please", "and", "type", "open", "here", "for"]
        return words.count <= 6 && words.contains(where: strong.contains) && words.allSatisfy { strong.contains($0) || soft.contains($0) } ? true : nil
    }

    /// "Always", "always allow": the yes that also ends the question for this kind of step in this place.
    public static func isAlways(_ text: String) -> Bool {
        let words = text.lowercased().split { !$0.isLetter }.map(String.init)
        return words.count <= 5 && words.contains("always") && answer(text) == true
    }

    /// "Mute yourself", "go on mute": said in a listening session, it closes the microphone until the button is clicked.
    public static func isMute(_ request: String) -> Bool {
        let t = request.lowercased().split { !$0.isLetter }.joined(separator: " ")
        return t.wholeMatch(of: #/((hey|ok|okay|please|just|can you|could you|now) )*(mute( yourself| your self| the mic| the microphone| it)?|go (on )?mute|be quiet|stay quiet)( (now|please|ok|okay|for now|for a bit|for a while))*/#) != nil
    }

    /// "Hang up", "that's all": said in a listening session, it ends the session.
    public static func isGoodbye(_ request: String) -> Bool {
        let t = request.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return t.wholeMatch(of: #/(ok(ay)?,? )?(can (we|you) )?(hang up|end the call|hang up and end the call|stop listening|goodbye|bye|that's all|that is all)( now| for now)?/#) != nil
    }

    /// What the person wants done to Glide's own writing on screen, if that is what the words are about.
    public enum Restyle: Equatable { case ink(String), bigger, smaller, clear }
    public static func restyle(_ request: String) -> Restyle? {
        let t = request.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            .replacing(#/^((ok(ay)?|yeah|cool|nice|um|uh|and|now|please),? )*(can you |could you )?(actually |just )?/#, with: "")
        if let m = t.wholeMatch(of: #/(?:write|make|show|put|do) (?:that|it|this|the text|the writing|your answer|the answer) (?:in )?(red|yellow|green|blue|orange|pink|purple|white)/#) { return .ink(String(m.1)) }
        if let m = t.wholeMatch(of: #/(?:change|make) the colou?r (?:to )?(red|yellow|green|blue|orange|pink|purple|white)/#) { return .ink(String(m.1)) }
        if t.wholeMatch(of: #/(?:make|write) (?:that|it|this|the text|the writing|your answer|the answer) (?:way |much |a bit |a little |even )?(?:bigger|larger)|bigger/#) != nil { return .bigger }
        if t.wholeMatch(of: #/(?:make|write) (?:that|it|this|the text|the writing|your answer|the answer) (?:way |much |a bit |a little |even )?smaller|smaller/#) != nil { return .smaller }
        if t.wholeMatch(of: #/(?:get rid of|remove|clear|hide) (?:that|it|this|the text|the writing|your answer|the answer)/#) != nil { return .clear }
        return nil
    }

    /// A request without the ways a spoken one begins and ends: "Okay, so I want you to just open up Chrome for me" is "open up Chrome".
    /// "Can you hear me?", with or without a greeting or a name in front, and nothing else asked in it.
    static func soundCheck(_ request: String) -> Bool {
        let t = request.lowercased().trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        return t.wholeMatch(of: #/((hey|hi|hello|ok|okay|so|and)[ ,]+)*(\w+[ ,]+)?(can|do|could|did) you hear me( now| ok| okay| alright| properly| clearly)?/#) != nil
    }

    static func bare(_ request: String) -> String {
        let edges = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        var t = request.trimmingCharacters(in: edges)
        // the ways a spoken request begins, peeled off until none is left: "Okay, so I want you to just open up..."
        var peeled = true
        while peeled {
            peeled = false
            for head in ["hey", "okay", "ok", "so", "now", "uh", "um", "and", "then", "also", "first", "please", "can you", "could you", "would you", "will you",
                         "you can", "i want you to", "i need you to", "i want to", "i will", "i'll", "let's", "go ahead and", "just"] {
                guard t.lowercased().hasPrefix(head), let next = t.dropFirst(head.count).first, next == " " || next == "," else { continue }
                t = String(t.dropFirst(head.count)).trimmingCharacters(in: edges)
                peeled = true
            }
        }
        for tail in [" please", " for me", " now"] where t.lowercased().hasSuffix(tail) { t = String(t.dropLast(tail.count)) }
        return t
    }

    /// "Go back to Claude and Ty. Did you...": a speech model drops the end of "type" before a pause, and the order to type is lost
    /// with it. Seen in a session on 16 Dec 2026, where Glide then answered the dictated question itself.
    // shortcut: the one word measured so far; add another command word here when a session shows it cut the same way
    public static func mend(_ spoken: String) -> String {
        spoken.replacing(#/(?i)\b(and|then|now|here|just|please|to) (?:ty|tie|typ)[.,:]? +(?=[A-Z"])/#) { "\($0.1) type: " }
    }

    /// What the words ask about Glide's own thinking: to be told it, or to move it to this Mac, to both, to Claude or to ChatGPT.
    public enum Thinks: Equatable { case tell, local, hybrid, claude, chatgpt }
    /// "Change the model to Claude", "use the local model", "which model are you using?". `after` is the request before this one:
    /// "change it to Claude" is about the model only when that one was.
    /// shortcut: "the model" is always Glide's own, even with a model picker on screen; read the screen first if that ever bites.
    static func thinks(_ request: String, after: String = "") -> Thinks? {
        let t = request.lowercased().split { !$0.isLetter }.joined(separator: " ")
        // words to pass on ("ask ChatGPT which model you use") are a task for the screen
        guard t.split(separator: " ").count <= 16, !t.contains(#/\b(ask|type|write|search|google|message|email|reply)\b/#) else { return nil }
        if t.contains(#/\b(which|what) (ai |llm )?(model|brain|llm) (are|is|do|does|am|did)\b.*\b(you|glide|i talking)\b|\bare you (using |running |on )?(the |a )?(local|claude|chat ?gpt|qwen)\b|\bam i talking (to|with) (the |a )?(local|claude|chat ?gpt)/#) { return .tell }
        if t.contains(#/^((switch|change|go|set)( it| back| the mode)? to |use |turn on )?hybrid( mode)?$/#) { return .hybrid }
        let who = "(claude|chat ?gpt|gpt|local|qwen|this mac|offline|hybrid|both)", the = "(?:the |a |my |your )?"
        var forms = [
            #"\b(?:change|switch|set|swap|move|put|turn|make|use)\b.*\b(?:model|brain|llm)\b.*\b(?:to|as|into|with|on|be) \#(the)\#(who)\b"#,  // change the model to Claude
            #"\b(?:use|try|switch to|change to|go back to|run on|move to) \#(the)\#(who)(?: s)? (?:model|brain|llm)\b"#,                       // use the local model
            #"\b(?:think|thinking|plan|planning) (?:with|on) \#(the)\#(who)\b"#,                                                             // think with Claude
            #"\buse \#(who) instead\b"#,
            #"^(?:(?:switch|change|go|set)(?: it| back| the mode)? to |use |turn on )?\#(who) (?:only|mode)$"#,                                   // Claude only
        ]
        if !after.isEmpty, thinks(after) != nil {  // the talk is already about the model, so "it" is the model
            forms.append(#"\b(?:change|switch|set|swap|move|put|make)\b (?:it|that|this|yourself|you) (?:back )?(?:to|into|as|on) \#(the)\#(who)\b"#)
            forms.append(#"^(?:(?:ok(?:ay)?|no|yes|and|now|please|can you|could you) )*(?:use|try|switch to|change to) \#(the)\#(who)(?: now| please)?$"#)
        }
        for form in forms {
            guard let m = t.firstMatch(of: try! Regex(form)), let w = m.output[1].substring else { continue }
            return w == "claude" ? .claude : w.hasSuffix("gpt") ? .chatgpt : ["hybrid", "both"].contains(w) ? .hybrid : .local
        }
        return nil
    }

    /// "Go to WhatsApp", "switch back to the Claude tab": the name of the place, so the browser's own tabs are looked through first.
    static func goTo(_ request: String) -> String? {
        let t = bare(request).lowercased()
        guard let m = t.wholeMatch(of: #/(?:(?:go|switch|come|get|move|jump)(?: back| over)?|take me(?: back)?|back) to (?:back to )?(?:the |my )?(.+?)(?: tab| page| site| website| window)?(?: again| in (?:google )?chrome| in (?:the |my )?browser| in safari)?/#)
        else { return nil }
        return m.1.split(separator: " ").count <= 4 ? String(m.1) : nil
    }

    /// Requests that need no model at all: "open Chrome", "go to github.com", "google air fryers". Nil for everything else.
    static func instant(_ request: String, apps: [String], steering: Bool = false) -> [String: Any]? {
        let t = bare(request)
        func search(_ base: String, _ key: String, _ query: Substring) -> [String: Any] {
            var c = URLComponents(string: base)!
            c.queryItems = [URLQueryItem(name: key, value: String(query))]
            return ["do": "open_url", "url": c.url!.absoluteString]
        }
        // the window in front, the page and the screen: said in a few fixed ways, they need no thought either
        let l = t.lowercased()
        if l.wholeMatch(of: #/(go |make (it|this) )?full ?screen/#) != nil { return ["do": "window", "to": "full_screen"] }
        if l.wholeMatch(of: #/(exit|leave|close) full ?screen/#) != nil { return ["do": "window", "to": "leave_full_screen"] }
        if l.wholeMatch(of: #/minimi[sz]e( (this|it|the window|this window))?/#) != nil { return ["do": "window", "to": "minimize"] }
        if l.wholeMatch(of: #/(hide|minimi[sz]e) (all |every |all the |the )?other (apps|app|windows)|hide others/#) != nil { return ["do": "window", "to": "hide_others"] }
        if l.wholeMatch(of: #/close (this|the) window/#) != nil { return ["do": "window", "to": "close"] }
        if let m = l.wholeMatch(of: #/scroll (down|up)/#) { return ["do": "key", "keys": m.1 == "down" ? "pagedown" : "pageup"] }
        // one key, said as a word: the way a game or a list is steered by voice ("Left. Down. Left. Up.")
        // ("Right." on its own is agreement far more often than a key: it is the key only with "press" or "arrow", or between other arrows)
        if let m = l.wholeMatch(of: #/(?:(press|hit|go) )?(left|right|up|down)( arrow)?/#), m.2 != "right" || m.1 != nil || m.3 != nil || steering {
            return ["do": "key", "keys": String(m.2)]
        }
        if let m = l.wholeMatch(of: #/(?:press|hit) (?:the )?(enter|return|escape|space|tab)(?: key)?/#) { return ["do": "key", "keys": m.1 == "enter" ? "return" : String(m.1)] }
        if l.wholeMatch(of: #/(take|save) a screenshot|screenshot( this| the screen)?|save (this|it) as a screenshot/#) != nil { return ["do": "screenshot"] }
        // a plain "search for X" is left to the model: it usually means the search box of the app in front
        if let m = t.wholeMatch(of: #/(?i)(?:search youtube for|youtube) (.+)|search (?:for )?(.+) on youtube/#), let q = m.1 ?? m.2 {
            return search("https://www.youtube.com/results", "search_query", q)
        }
        if let m = t.wholeMatch(of: #/(?i)(?:google|search google for|search the web for) (.+)|search (?:for )?(.+) on google/#), let q = m.1 ?? m.2 {
            return search("https://www.google.com/search", "q", q)
        }
        guard let m = t.wholeMatch(of: #/(?i)(open up|open|launch|start|go to|switch to) (.+)/#) else { return nil }
        var what = String(m.2)
        if what.lowercased().hasPrefix("back to ") { what = String(what.dropFirst(8)) }  // "go to back to Chrome", as it is sometimes said
        // a site as it is said and as the speech model writes it: "amazon helper demo dot com", "Amazon HelperDemo.com"
        var joined = what.replacingOccurrences(of: " dot ", with: ".", options: .caseInsensitive)
        if joined.lowercased().hasPrefix("the ") { joined = String(joined.dropFirst(4)) }
        joined = joined.replacingOccurrences(of: " ", with: "").lowercased()
        if joined != what, joined.wholeMatch(of: #/[a-z0-9-]+(\.[a-z0-9-]+)*\.(com|org|net|in|io|ai|co|app|dev|me|tv|us|uk|gov|edu|info|so|new)/#) != nil { what = joined }
        if what.wholeMatch(of: #/(https?:\/\/)?[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+(\/\S*)?/#) != nil {
            return ["do": "open_url", "url": what.contains("://") ? what : "https://" + what]
        }
        // only a name that is wholly an installed app's name: "open notes from the meeting" is not the Notes app
        func words(_ s: String) -> Set<String> { Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)) }
        let asked = words(what).subtracting(["the", "my", "app", "application", "browser"])
        // "go to calendar" in a browser on Gmail means the website: names that are a Mac app and a web service both go to the model, which sees what is in front
        if m.1.lowercased() == "go to", asked.isSubset(of: ["calendar", "mail", "maps", "photos", "contacts", "news", "music", "notes"]) { return nil }
        guard !asked.isEmpty, let app = Agent.app(named: what, among: apps), asked.isSubset(of: words(app)) else { return nil }
        return ["do": "open_app", "name": app]
    }

    /// Can this be started at once, with no model, while the person is still saying the rest?
    /// `whole`: the words ended as a sentence. A search takes every word that follows it, so only the end of the sentence shows
    /// where it stops: "google cats and dogs" is not started at "google cats".
    public static func needsNoThought(_ request: String, whole: Bool = true) -> Bool {
        guard let a = instant(request, apps: Agent.installedApps()) else { return false }
        return whole || !((a["url"] as? String)?.contains("?") ?? false)
    }

    /// One spoken or typed request, start to finish.
    /// `overheard`: said in an open listening session with no name, so it may not have been said to Glide at all.
    /// `spoken`: the words came through the microphone, so a speech model wrote them down.
    public func handle(_ said: String, heard overheard: Bool = false, spoken: Bool = false) -> [String: Any] {
        let text = spoken ? Pilot.mend(said) : said
        unsure = overheard && question == nil && config.skipOthers  // an answer to Glide's own question is for Glide
        self.spoken = spoken
        // A task still with Claude Code is replaced by this one: it is taken back if not yet picked up, and its late steps are refused.
        replaced = via == "Claude Code" && began > 0 ? request : nil
        lock.lock()
        pending = nil
        lock.unlock()
        record("handed_off", "Passed to Claude Code, which did not report back.")  // only when the request before this one was left open
        agent.cancelled = false
        _ = agent.takePicture()  // a picture nobody used belongs to the request before
        (heard, began, via, tokens) = (text, CFAbsoluteTimeGetCurrent(), "This Mac", (0, 0))
        if let q = question {
            request += "\n(You asked: \(q) The user answered: \(text))"
            question = nil
        } else {
            request = text
            trail = []
            failed = []
            sawKept = false
        }
        agent.said = request
        agent.reading = Pilot.isQuestion(text)
        // going somewhere or closing something in a browser is about its tabs, whether or not the word is said
        agent.tabs = text.range(of: #"\b(tabs?|pages?|close|closed|switch|go(ing)? (back )?to|back to)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
        agent.before = talk.last.map { CFAbsoluteTimeGetCurrent() - $0.at < 120 ? $0.said : "" } ?? ""

        // words from an open microphone may be a video's or a call's: those wait until the planner has taken them as meant for Glide (below)
        if let memory, !unsure, let fact = Pilot.toRemember(request) { return remember(fact, in: memory) }
        // a sound check gets its answer at once ("Hey Glide, can you hear me?" was answered "I am not sure what to do", 17 Dec 2026)
        if !unsure, Pilot.soundCheck(request) { return finish(.idle, "done", "Yes, I can hear you.") }
        // "change the model to Claude" is about Glide itself, not a page ("Opened claude.ai", then "I don't see a model selector", 18 Dec 2026)
        if !unsure, !text.contains("\n"), let what = Pilot.thinks(text, after: talk.last.map({ CFAbsoluteTimeGetCurrent() - $0.at < 120 ? $0.asked : "" }) ?? "") { return think(what) }

        // a route the person taught comes first, even for words that are simple enough to need no model
        if let hit = recipes.find(request) {
            let recipe = recipes.all[hit.index]
            onState?(.acting, recipe.name)
            if replay(recipe, hit.slots) {
                recipes.used(hit.index)
                log.write(["do": "recipe", "name": recipe.name])
                via = "Recipe"
                return finish(.idle, "done", "Done.")
            }
            if ["denied", "declined", "interrupted"].contains(lastStatus) { return finish(.stopped, lastStatus, lastDetail) }
            // the screen no longer fits the recipe: carry on from here with a model
        }

        // "go to WhatsApp" in the browser, with WhatsApp open in a tab: that tab, at once. Said with the person's own word for it,
        // so no title a page gave itself is repeated back.
        if !request.contains("\n"), let name = Pilot.goTo(request), agent.goToTab(name) != nil {
            onState?(.acting, "")
            log.write(["do": "instant", "tab": true])
            via = "Instant"
            return finish(.idle, "done", "Switched to the \(name) tab.")
        }

        // "open Chrome", "go to github.com": nothing to think about, so no model is asked
        if !request.contains("\n"), let quick = Pilot.instant(request, apps: Agent.installedApps(), steering: steering) {
            onState?(.acting, "")
            _ = agent.read()  // "close this window" means the app in front now, not the one the last request read
            let r = run([quick])
            switch r["status"] as? String {
            case "done":
                log.write(["do": "instant"])
                via = "Instant"
                if quick["do"] as? String == "key", ["left", "right", "up", "down"].contains(quick["keys"] as? String ?? "") { arrow = CFAbsoluteTimeGetCurrent() }
                let what = quick["name"] as? String ?? URL(string: quick["url"] as? String ?? "")?.host?.replacingOccurrences(of: "www.", with: "") ?? "it"
                switch quick["do"] as? String {
                case "open_app", "open_url": return finish(.idle, "done", "Opened \(what).")
                case "screenshot": return finish(.idle, "done", "Saved to your Desktop.")
                default: return finish(.idle, "done", "Done.")
                }
            case "error":  // it did not work as a shortcut: the model gets the request, and is told what failed
                if let line = Pilot.needsPerson(r) { return finish(.stopped, "error", line) }
            default: return finish(.stopped, r["status"] as? String ?? "error", detail(r))  // a rule or the person said no
            }
        }

        if config.brain == "connected" { return handOff("Glide is set to use the connected AI for everything") }
        return work(text)
    }

    /// Plans and acts, round after round, until the task is done: with the local model, or with Claude when `key` is the person's API key.
    private func work(_ text: String, key: String? = nil) -> [String: Any] {
        let cloud = key != nil
        // A local failure goes to the connected AI only when one can be reached. Otherwise the real reason is the useful thing to say:
        // "is LM Studio running?" helps, "nothing is connected" would hide it. And the connected AI itself has nobody left to pass a task to.
        func stuck(_ why: String, _ line: String) -> [String: Any] {
            !cloud && config.brain == "auto" && reachable ? handOff(why) : finish(.stopped, "error", Pilot.plain(line))
        }
        // A task the connected AI was paid to work out is kept, so the same request replays next time with no model at all.
        // An answer is not: asked again, a question wants the answer, not the steps that found it.
        func finished(_ line: String, read: Bool = false) -> [String: Any] {
            if cloud, !read, !request.contains("\n"), let recipe = try? Recipes.make(name: String(request.prefix(48)), trigger: request, request: request, trail: trail) {
                recipes.save(recipe)
            }
            return finish(.idle, "done", Pilot.account(trail, said: line, read: read) ?? line)
        }
        let name = key == Brain.onChatGPT ? "ChatGPT" : "Claude"
        if cloud { via = key == Brain.onPlan || key == Brain.onChatGPT ? "\(name), on your plan" : "Claude, on your key" }
        var failures = 0, refusals = 0, empty = 0, before = Data()
        // Local rounds are free, so a long task gets room. What ends a task that is going nowhere is the same steps on the same screen.
        for round in 0..<(cloud ? 12 : 20) {
            if agent.cancelled { return finish(.idle, "cancelled", "") }
            let quiet = unsure && round == 0 && trail.isEmpty  // nothing lights up for words that may be a video or a call, and whoever plans is told
            if !quiet { onState?(cloud ? .thinkingClaude : .thinkingLocal, text) }
            var plan: Plan
            // a plan made elsewhere only gets a screen the settings allow out of this Mac
            let screen = cloud ? cloudScreen(reading: Pilot.isQuestion(text)) : agent.read()
            if !cloud, config.level(app: agent.screen.appName, host: agent.screen.host) == "look" { sawKept = true }
            do {
                // a picture of the screen and the talk so far stay on this Mac: Claude plans from the request and the list
                plan = try brain.plan(request: request, screen: screen, history: trail.map { Pilot.describe($0, label: $0["label"] as? String) } + failed,
                                      key: key, picture: cloud ? nil : agent.takePicture(), talk: cloud ? [] : recent(), heard: quiet, spoken: spoken && round == 0)
            } catch {
                log.write(["do": "plan_failed", "with": cloud ? name.lowercased() : "local", "detail": "\(error)"])  // so "nothing happened" can be explained afterwards
                return stuck("the local model did not answer", "\(error)")
            }
            plan.actions = Agent.tidy(plan.actions) { [agent] id in agent.screen.elements[id].map { $0.role == "radiobutton" && !$0.inWeb } ?? false }
            let fresh = typed.flatMap { CFAbsoluteTimeGetCurrent() - $0.at < 600 ? (text: $0.text, label: $0.label) : nil }
            plan.actions = Pilot.goesOn(plan.actions, after: fresh, request: text) { [agent] id in agent.screen.elements[id]?.label }
            let kept = Pilot.once(plan.actions, done: trail, showing: agent.screen.host)
            if !kept.dropped.isEmpty {
                log.write(["do": "repeat_dropped", "steps": kept.dropped.joined(separator: ", ")])
                let note = "Already done and showing now: \(kept.dropped.joined(separator: ", ")). Never again: go on with the rest of the request on this screen."
                if !failed.contains(note) { failed.append(note) }
                plan.actions = kept.actions
                if plan.actions.isEmpty, !plan.done { continue }  // only the repeat was asked for: the planner looks again, told it is done
            }
            log.write(key == Brain.onPlan ? ["do": "claude_plan", "model": config.planModel, "in": plan.tokensIn, "out": plan.tokensOut, "ms": plan.ms]
                : key == Brain.onChatGPT ? ["do": "chatgpt_plan", "model": config.chatgptModel, "in": plan.tokensIn, "out": plan.tokensOut, "ms": plan.ms]
                : cloud ? ["do": "claude_api", "model": config.claudeModel, "in": plan.tokensIn, "out": plan.tokensOut, "ms": plan.ms]
                : ["do": "plan", "ms": plan.ms, "steps": plan.actions.count, "lines": screen["count"] as? Int ?? 0])
            tokens = (tokens.0 + plan.tokensIn, tokens.1 + plan.tokensOut)
            if agent.cancelled { return finish(.idle, "cancelled", "") }  // stopped while the model was thinking: what it came back with is dropped, an answer included
            if plan.actions.contains(where: { $0["do"] as? String == "ignore" }) {  // not for Glide: no line in the Activity list, nothing remembered or shown
                log.write(["do": "skipped", "chars": heard.count])
                began = 0
                onState?(.idle, "")
                onSkipped?()
                return ["status": "skipped", "say": ""]
            }
            if unsure, round == 0, let memory, let fact = Pilot.toRemember(request) { return remember(fact, in: memory) }
            // each way of going nowhere is told to the planner once, and ends the task the second time
            func again(_ why: String, _ line: String) -> [String: Any]? {
                failures += 1
                failed.append("FAILED: \(why)")
                return failures == 2 ? stuck(why, line) : nil
            }
            if let h = plan.actions.first(where: { $0["do"] as? String == "hand_off" }) {
                let why = h["why"] as? String ?? "no reason given"
                if cloud { return finish(.stopped, "error", "\(name) stopped here: \(why)") }
                if config.brain != "local", reachable { return handOff(why) }
                // With nothing connected the local model carries on itself rather than giving up at the first hard task.
                refusals += 1
                if refusals == 2 { return finish(.stopped, "error", config.brain == "local" ? "That needs Claude or ChatGPT, and Glide is set to this Mac only."
                    : Pilot.connectFirst) }
                failed.append("FAILED: hand_off (there is nobody to hand this to: do it yourself, one screen at a time)")
                continue
            }
            // A question back is the last resort. When the local model's whole first answer is one question and Claude can be reached,
            // Claude is asked first: it may know what the local model did not (17 Dec 2026: asked which of two image models is better,
            // one of them not on the page, the local model asked which model was meant). A few words are left alone: when they were
            // misheard, the question is the right answer and Claude could only ask it later.
            if !cloud, round == 0, trail.isEmpty, config.brain == "auto", reachable, plan.actions.count == 1,
               plan.actions[0]["do"] as? String == "ask_user", request.split(separator: " ").count >= 8 {
                return handOff("the local model could only ask a question back: \(plan.actions[0]["question"] as? String ?? plan.say)")
            }
            // Nothing done and nothing said reads as not having heard. The planner is asked once more, and after that Glide says so itself.
            if plan.actions.isEmpty, trail.isEmpty, plan.say.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if unsure {  // words that may not have been meant for Glide: left alone, as "ignore" is
                    log.write(["do": "skipped", "chars": heard.count])
                    began = 0
                    onState?(.idle, "")
                    onSkipped?()
                    return ["status": "skipped", "say": ""]
                }
                empty += 1
                // twice nothing: Claude gets it when Claude can be reached and there was something to go on
                if empty == 2, !cloud, config.brain == "auto", reachable, request.split(separator: " ").count >= 4 { return handOff("the local model gave no step and no answer") }
                if empty == 2 { return finish(.idle, "done", "I heard you, but I am not sure what to do. Say it once more, with the app or tab by name.") }
                failed.append("FAILED: you gave no step and no answer. Do what the user asked now, or answer them in one short line.")
                continue
            }
            if plan.actions.isEmpty { return finished(plan.say, read: true) }
            let looked = plan.actions.contains { $0["do"] as? String == "look" }
            if cloud, looked {
                if let end = again("look (a picture of the screen never leaves this Mac)", "Claude needed to see the screen, and pictures of it stay on this Mac.") { return end }
                continue
            }
            var shape = Data((screen["elements"] as? String ?? "").utf8)
            shape.append((try? JSONSerialization.data(withJSONObject: plan.actions, options: [.sortedKeys])) ?? Data())
            if shape == before {
                if let end = again("those same steps changed nothing on screen", "Nothing changed when I tried that. Point at it and say \"this\", or say it another way.") { return end }
                continue
            }
            before = shape
            onState?(.acting, plan.say)
            if let last = plan.actions.last(where: { ["type", "add", "paste"].contains($0["do"] as? String ?? "") }), let text = last["text"] as? String {
                let now = CFAbsoluteTimeGetCurrent(), adds = last["do"] as? String == "add"
                // what is added joins the message it was added to, so "send the message" and "put it back" mean all of it
                let label = (last["id"] as? String).flatMap { agent.screen.elements[$0]?.label } ?? ""
                if adds, let typed, now - typed.at < 600 { self.typed = (typed.text + " " + text, now, label) } else if adds || text.count >= 25 { typed = (text, now, label) }
            }
            let r = run(plan.actions)
            switch r["status"] as? String {
            case "done":
                if plan.done, !looked, r["partial"] == nil { return finished(plan.say) }  // a plan cut short at a change of tab goes on from the new page
            case "cancelled":
                return finish(.idle, "cancelled", "")
            case "ask_user":
                question = detail(r)
                return finish(.idle, "ask_user", question ?? "")
            case "error":
                if let line = Pilot.needsPerson(r) { return finish(.stopped, "error", line) }
                failures += 1
                if failures == 2 { return stuck("the plan failed twice: \(detail(r))", detail(r)) }
            default:  // a rule or the person said no, or the person took over: never work around it
                return finish(.stopped, r["status"] as? String ?? "error", detail(r))
            }
        }
        return stuck("the task did not finish in \(cloud ? 12 : 20) rounds", "That was more steps than I take in one go, so I stopped part way. Tell me the next step and I will carry on.")
    }

    private var lastStatus = ""
    private var lastDetail = ""

    /// Which element a recipe step means. Several with the same role and name: the first on screen, every time.
    /// An unnamed one only when it is the only one, because "some text field" is a guess.
    static func pick(_ elements: [String: Element], role: String, label: String) -> String? {
        let hits = elements.filter { $0.value.role == role && $0.value.label == label }.keys
        guard !label.isEmpty || hits.count == 1 else { return nil }
        return hits.min { (Int($0.dropFirst()) ?? 0) < (Int($1.dropFirst()) ?? 0) }
    }

    /// Replays a recipe with no model: each element is found again on the live screen by its role and label.
    private func replay(_ recipe: Recipe, _ slots: [String: String]) -> Bool {
        lastStatus = ""
        _ = agent.read()  // a first step that is a key or a window move acts on the app in front now
        for raw in recipe.steps {
            var step: [String: Any] = Recipes.fill(raw, slots)
            if let role = raw["role"], let label = raw["label"] {
                _ = agent.read()
                guard let id = Pilot.pick(agent.screen.elements, role: role, label: label) else { return false }
                step["id"] = id
            }
            let r = run([step])
            if r["status"] as? String != "done" {
                lastStatus = r["status"] as? String ?? ""
                lastDetail = detail(r)
                return false
            }
        }
        return true
    }

    /// What is on screen, for a plan made away from this Mac. Apps set to look or blocked stay here.
    /// `reading`: the request is a question about the page, so Claude or ChatGPT gets the longer list the local model gets for one.
    private func cloudScreen(app: String? = nil, reading: Bool = false) -> [String: Any] {
        (agent.tabs, agent.reading) = (true, reading)  // not what the last request said here happened to leave behind
        let s = agent.read(app: app)
        // what leaves this Mac never names the app or site that was held back
        let kept: [String: Any] = ["status": "error", "detail": "that app or site is kept on this Mac by Glide's settings, so it is not sent anywhere"]
        guard s["status"] as? String == "ok" else { return (s["detail"] as? String ?? "").contains("is blocked in Glide's settings") ? kept : s }
        let level = config.level(app: agent.screen.appName, host: agent.screen.host)
        if level == "look" || level == "blocked" {
            agent.screen.clear()
            return kept
        }
        return s
    }

    static let connectFirst = "This one needs Claude or ChatGPT, and neither is connected. Pick one in Glide's Settings, under Connected AI, then ask again."

    private func handOff(_ why: String) -> [String: Any] {
        // The AI the person picked plans it, on their own plan. A Claude Code session that is listening comes before that only when
        // the pick is Claude or nothing (it is Claude either way), and their API key comes last.
        let picked = connected
        if !claudeConnected || picked == Brain.onChatGPT, let key = picked ?? apiKey() {
            log.write(["do": "hand_off", "why": why, "to": key == Brain.onPlan ? "plan" : key == Brain.onChatGPT ? "chatgpt" : "api"])
            if sawKept { (trail, failed) = ([], []) }  // notes and steps taken on a screen kept on this Mac do not follow the task off it
            return work(request, key: key)
        }
        guard claudeConnected else { return finish(.stopped, "error", Pilot.connectFirst) }
        log.write(["do": "hand_off", "why": why])
        via = "Claude Code"
        if replaced == request { replaced = nil }  // asked again in the same words: this is the live task now
        asked += 1
        // Claude gets the words and where the user is, never the screen itself: it reads that when it starts the task.
        // Apps kept on this Mac by the settings are not even named.
        let seen = cloudScreen()
        let msg: [String: Any] = ["status": "ok", "id": "r\(asked)", "request": request, "app": seen["app"] ?? "", "site": seen["site"] ?? "", "heard": unsure]
        lock.lock()
        pending = msg
        lock.unlock()
        onState?(.thinkingClaude, "Asking Claude")
        return ["status": "handed_off", "why": why]
    }

    /// The commands the Claude plugin (and `Glide send`) can give over the local socket.
    public func command(_ msg: [String: Any]) -> [String: Any] {
        switch msg["cmd"] as? String {
        case "status":
            return ["status": "ok", "trusted": agent.trusted, "brain": config.brain, "claude": claudeConnected, "recipes": recipes.all.count]
        case "screen":
            return cloudScreen(app: msg["app"] as? String)
        case "tile_check":
            return agent.tileCheck()
        case "run":
            guard let actions = msg["actions"] as? [[String: Any]] else { return ["status": "error", "detail": "run needs \"actions\""] }
            if agent.cancelled {  // the person said stop while an AI app was driving: it is told once, and the next task starts clean
                agent.cancelled = false
                return ["status": "cancelled", "detail": "the person stopped this task", "results": []]
            }
            if let told = msg["request"] as? String, !told.isEmpty, told == replaced {
                return ["status": "cancelled", "detail": "the person asked for something else instead", "results": []]
            }
            onState?(.acting, "")
            agent.remote = true
            defer { agent.remote = false }
            // judged by the task the AI app says it is on: "send it", said to Glide an hour ago, is not a yes to this send
            agent.said = msg["request"] as? String ?? ""
            agent.before = ""
            if let told = msg["request"] as? String, !told.isEmpty, told != request {  // Claude started a different task
                request = told
                trail = []
                failed = []
            }
            let r = run(actions)
            if r["status"] as? String != "done" { onState?(.thinkingClaude, detail(r)) }
            return r
        case "save_recipe":
            guard let name = msg["name"] as? String, let trigger = msg["trigger"] as? String else {
                return ["status": "error", "detail": "save_recipe needs \"name\" and \"trigger\""]
            }
            do {
                let recipe = try Recipes.make(name: name, trigger: trigger, request: request, trail: trail)
                recipes.save(recipe)
                return ["status": "ok", "steps": recipe.steps.count]
            } catch {
                return ["status": "error", "detail": "\(error)"]
            }
        case "say":
            return finish(.idle, "ok", msg["text"] as? String ?? "")
        case "ask":
            guard let text = msg["text"] as? String, !text.isEmpty else { return ["status": "error", "detail": "ask needs \"text\""] }
            return handle(text)
        default:
            return ["status": "error", "detail": "unknown cmd \(msg["cmd"] ?? "nil")"]
        }
    }
}
