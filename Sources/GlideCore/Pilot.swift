import Foundation

/// Takes one request to the cheapest thing that can do it: a saved recipe, then the local model, then Claude.
/// Everything here runs on one work queue, except `poll`, which the socket thread calls.
public final class Pilot {
    public enum State { case idle, thinkingLocal, thinkingClaude, acting, stopped }

    public let agent: Agent
    public let brain: Brain
    public let recipes: Recipes
    let log: Log
    public var onState: ((State, String) -> Void)?
    public var onSteps: (([String], Int) -> Void)?
    /// Shows and speaks a line to the user.
    public var say: ((String) -> Void)?

    public private(set) var request = ""  // the task in hand, in the user's words: what the planner works from and a recipe trigger is matched to
    private var trail: [[String: Any]] = []  // steps that worked for this request, what a recipe is made from
    private var question: String?
    private let lock = NSLock()
    private var pending: [String: Any]?
    private var lastPoll = 0.0
    private var asked = 0

    public init(agent: Agent, brain: Brain, recipes: Recipes, log: Log) {
        self.agent = agent
        self.brain = brain
        self.recipes = recipes
        self.log = log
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
        onState?(state, text)
        if !text.isEmpty { say?(text) }
        return ["status": status, "say": text]
    }

    static func describe(_ a: [String: Any], label: String? = nil) -> String {
        switch a["do"] as? String {
        case "click": return "click \(label ?? a["target"] as? String ?? a["id"] as? String ?? "")"
        case "type": return "type \"\(a["text"] as? String ?? "")\"" + (label.map { " in \($0)" } ?? "")
        case "key": return "press \(a["keys"] as? String ?? "")"
        case "open_url": return "open \(URL(string: a["url"] as? String ?? "")?.host ?? "link")"
        case "open_app": return "open \(a["name"] as? String ?? "")"
        case "wait_for": return "wait for \(a["what"] as? String ?? "the app")"
        case "ask_user": return "ask you"
        default: return a["do"] as? String ?? "?"
        }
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
        for (a, res) in zip(actions, r["results"] as? [[String: Any]] ?? []) where res["status"] as? String == "ok" {
            trail.append(a.merging(res) { _, new in new })
        }
        return r
    }

    private func detail(_ r: [String: Any]) -> String {
        (r["results"] as? [[String: Any]])?.last?["detail"] as? String ?? ""
    }

    /// One spoken or typed request, start to finish.
    public func handle(_ text: String) -> [String: Any] {
        if let q = question {
            request += "\n(You asked: \(q) The user answered: \(text))"
            question = nil
        } else {
            request = text
            trail = []
        }

        if let hit = recipes.find(request) {
            let recipe = recipes.all[hit.index]
            onState?(.acting, recipe.name)
            if replay(recipe, hit.slots) {
                recipes.used(hit.index)
                log.write(["do": "recipe", "name": recipe.name])
                return finish(.idle, "done", "Done.")
            }
            if ["denied", "declined", "interrupted"].contains(lastStatus) { return finish(.stopped, lastStatus, lastDetail) }
            // the screen no longer fits the recipe: carry on from here with a model
        }

        if config.brain == "claude" { return handOff("Glide is set to use Claude for everything") }

        var failures = 0
        for _ in 0..<4 {
            onState?(.thinkingLocal, text)
            let plan: Plan
            do {
                plan = try brain.plan(request: request, screen: agent.read(), history: trail.map { Pilot.describe($0, label: $0["label"] as? String) })
            } catch {
                if config.brain == "auto" { return handOff("the local model did not answer") }
                return finish(.stopped, "error", "\(error)")
            }
            log.write(["do": "plan", "ms": plan.ms, "steps": plan.actions.count])
            if let h = plan.actions.first(where: { $0["do"] as? String == "hand_off" }) {
                if config.brain == "local" { return finish(.stopped, "error", "That needs Claude, and Glide is set to local only.") }
                return handOff(h["why"] as? String ?? "the local model passed it on")
            }
            if plan.actions.isEmpty { return finish(.idle, "done", plan.say) }
            onState?(.acting, plan.say)
            let r = run(plan.actions)
            switch r["status"] as? String {
            case "done":
                if plan.done { return finish(.idle, "done", plan.say) }
            case "ask_user":
                question = detail(r)
                return finish(.idle, "ask_user", question ?? "")
            case "error":
                failures += 1
                if failures == 2 {
                    if config.brain == "auto" { return handOff("the local plan failed twice: \(detail(r))") }
                    return finish(.stopped, "error", detail(r))
                }
            default:  // a rule or the person said no, or the person took over: never work around it
                return finish(.stopped, r["status"] as? String ?? "error", detail(r))
            }
        }
        if config.brain == "auto" { return handOff("the local model did not finish in 4 rounds") }
        return finish(.stopped, "error", "I could not finish that.")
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

    /// Whether what is on screen may be shown to Claude. Apps set to look or blocked stay on this Mac.
    private func cloudScreen(app: String? = nil) -> [String: Any] {
        let s = agent.read(app: app)
        guard s["status"] as? String == "ok" else { return s }
        let level = config.level(app: agent.screen.appName, host: agent.screen.host)
        if level == "look" || level == "blocked" {
            let what = agent.screen.host ?? agent.screen.appName
            agent.screen.clear()
            return ["status": "error", "detail": "\(what) is kept on this Mac by Glide's settings, so it is not shown to Claude"]
        }
        return s
    }

    private func handOff(_ why: String) -> [String: Any] {
        guard claudeConnected else {
            return finish(.stopped, "error", "This one needs Claude, and Claude is not connected. Open Claude Code with the Glide plugin, then ask again.")
        }
        log.write(["do": "hand_off", "why": why])
        asked += 1
        // Claude gets the words and where the user is, never the screen itself: it reads that when it starts the task.
        // Apps kept on this Mac by the settings are not even named.
        let seen = cloudScreen()
        let msg: [String: Any] = ["status": "ok", "id": "r\(asked)", "request": request, "app": seen["app"] ?? "", "site": seen["site"] ?? ""]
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
        case "run":
            guard let actions = msg["actions"] as? [[String: Any]] else { return ["status": "error", "detail": "run needs \"actions\""] }
            onState?(.acting, "")
            if let told = msg["request"] as? String, !told.isEmpty, told != request {  // Claude started a different task
                request = told
                trail = []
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
