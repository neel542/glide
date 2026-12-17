import Foundation

/// Settings the user can change. Missing keys in the file fall back to these defaults.
public struct Config: Codable {
    /// Where the thinking is done. local: on this Mac only, nothing leaves it. auto: this Mac first, the connected AI for what the
    /// local model cannot do (hybrid). connected: the connected AI plans everything, so no local model is needed.
    public var brain = "auto"
    /// The connected AI, each on the person's own plan and through its own app's sign-in: "claude" (the Claude Code command),
    /// "chatgpt" (the Codex command inside the ChatGPT app), or "" for none.
    public var connect = ""
    // Safety switches, all on by default. Each one is a tick in the menu's Safety list.
    /// Pause for a yes before anything that sends, deletes, pays or posts.
    public var askBeforeCommit = true
    /// Pause before typing a one-time code, a password, or an email address into a message.
    public var askBeforeSecrets = true
    /// Never type into password fields.
    public var blockPasswordFields = true
    /// Pause before opening a link to a site nobody named. The one switch that starts off: a website opens without a question (asked for on 16 Dec 2026).
    public var askBeforeLinks = false
    /// Respect the per-app levels below (ask, look, blocked).
    public var appLimits = true
    /// Stop the moment the person uses the mouse or keyboard.
    public var stopOnTouch = true

    /// Say replies out loud as well as writing them. Off: the written line on screen is the reply.
    public var speak = false
    /// Keep the microphone open and act when a request starts with the name below. Off until the person turns it on.
    public var wake = false
    public var wakeName = "Jarvis"
    /// How large the overlay is drawn: small, medium, large or huge.
    public var overlaySize = "large"
    /// In a listening session, leave alone what the microphone hears that was not said to Glide: a video, a call, a stray word.
    public var skipOthers = true
    /// The speech model. "english" hears English only, so no word of another language is mixed in; "many" hears 25 European languages.
    public var speech = "english"
    /// The full-size model writes what was said (about 4 GB on disk, fetched once) in place of the small one. It gets about half
    /// as many words wrong from a headset microphone. On by default where there is the memory for it.
    public var bestHearing = ProcessInfo.processInfo.physicalMemory >= 32 << 30
    /// The two keys that call Glide from any app: it listens and its type bar opens. Written as Glide's own key steps are.
    public var shortcut = "option+7"
    /// Names the speech model cannot know, written the way the person writes them. What is heard close to one of them becomes it.
    public var words: [String] = []
    public var localURL = "http://localhost:1234"
    /// The local model that plans. Empty: whichever chat model the local server has loaded, so a new install needs no name typed in.
    public var plannerModel = ""
    public var grounderModel = "holo-3.1-0.8b"
    /// The model your own Claude API key is used with, when you gave Glide one.
    public var claudeModel = "claude-opus-5-5"
    public var planModel = "sonnet"  // the model on a Claude plan, by the name Claude Code takes: sonnet, haiku or opus
    public var chatgptModel = ""     // the model on a ChatGPT plan. Empty: the one the ChatGPT app itself would use
    /// Short tips per app, added to the planner's prompt when that app is in front.
    public var notes = [
        "Google Chrome": "cmd+l focuses the address bar, cmd+t new tab, cmd+w close tab. To search the web use open_url with https://www.google.com/search?q=words+joined+by+plus.",
        "Safari": "cmd+l focuses the address bar, cmd+t new tab, cmd+w close tab. To search the web use open_url with https://www.google.com/search?q=words+joined+by+plus.",
        "Finder": "cmd+shift+g go to a folder path, cmd+n new window, cmd+shift+d Desktop, cmd+alt+l Downloads.",
        "Mail": "cmd+n new message, cmd+r reply, cmd+shift+d sends (always ask_user first).",
        "Notes": "cmd+n new note.",
        "Calculator": "A number goes in one digit at a time, in order: 12 is the 1 button, then the 2 button. Times is the × button, divided by is ÷, minus is −, and = ends the sum.",
        "linkedin.com": "To search LinkedIn use open_url with https://www.linkedin.com/search/results/all/?keywords=words+joined+by+plus.",
        "youtube.com": "On a video page these keys work without a click: k plays or pauses, f full screen, m mutes, j and l jump 10 seconds back and forward, shift+n next video. A video opens by clicking its title link in the list.",
    ]
    /// Well-known sites nobody needs to be asked about, on top of the person's own list below. Whole domains, so a look-alike address still asks.
    public static let knownSites = [
        "whatsapp.com", "twitter.com", "gmail.com", "zoom.us", "canva.com", "reddit.com", "microsoft.com", "office.com", "live.com", "outlook.com",
        "bing.com", "duckduckgo.com", "openai.com", "anthropic.com", "figma.com", "dropbox.com", "spotify.com", "netflix.com", "telegram.org",
        "discord.com", "twitch.tv", "pinterest.com", "medium.com", "stackoverflow.com", "tiktok.com", "threads.com", "quora.com", "icloud.com",
        "yahoo.com", "nytimes.com", "bbc.com", "bbc.co.uk", "imdb.com", "airtable.com", "asana.com", "trello.com", "calendly.com", "vimeo.com",
        "booking.com", "airbnb.com", "skyscanner.com", "makemytrip.com", "flipkart.com", "zomato.com", "swiggy.com", "blinkit.com",
        "sheets.new", "docs.new", "slides.new",  // Google's own short links for a new file
    ]
    /// Sites Glide may open without asking.
    public var trustedHosts = [
        "google.com", "youtube.com", "wikipedia.org", "amazon.com", "amazon.in", "github.com", "apple.com", "linkedin.com",
        "x.com", "instagram.com", "facebook.com", "claude.ai", "chatgpt.com", "notion.so", "slack.com",
    ]
    /// What the person answered "Always allow" to: "send@web.whatsapp.com" is sending on that site. It is not asked about there again.
    public var alwaysAllow: [String] = []
    /// App name or site to a level. ask: confirm every action. look: read only. blocked: not even read.
    // System Settings and Seller Central had limits here until 16 Dec 2026, when fewer were asked for. What is left is where one wrong step
    // cannot be taken back: apps that run what is typed into them, password stores and banks.
    public var levels = [
        "Terminal": "blocked", "iTerm2": "blocked", "Passwords": "blocked", "1Password": "blocked", "Keychain Access": "blocked",
        "paypal.com": "look", "hdfcbank.com": "look",
        "icicibank.com": "look", "onlinesbi.sbi": "look", "axisbank.com": "look", "kotak.com": "look",
    ]

    /// Apps and sites where pressing Return sends a message, so Return there counts as sending.
    public var returnSends = [
        "Messages", "WhatsApp", "Slack", "Telegram", "Discord", "Signal", "Microsoft Teams", "Mail",
        "web.whatsapp.com", "mail.google.com", "app.slack.com", "messenger.com", "instagram.com", "x.com", "linkedin.com",
        "facebook.com", "teams.microsoft.com", "discord.com", "outlook.live.com", "outlook.office.com", "sellercentral.amazon",
    ]

    public init() {}

    static func fits(_ key: String, app: String, host: String?) -> Bool {
        let k = key.lowercased()
        return k == app.lowercased() || (host.map { $0 == k || $0.hasSuffix("." + k) || $0.hasPrefix(k + ".") } ?? false)
    }

    public func returnSends(app: String, host: String?) -> Bool {
        returnSends.contains { Config.fits($0, app: app, host: host) }
    }

    public static func load(_ file: URL) -> Config {
        guard var saved = (try? JSONSerialization.jsonObject(with: Data(contentsOf: file))) as? [String: Any],
              var all = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(Config()))) as? [String: Any]
        else { return Config() }
        // tips are taken one by one, so a tip that ships later reaches a settings file that names tips of its own
        if let own = saved["notes"] as? [String: Any], var notes = all["notes"] as? [String: Any] {
            notes.merge(own) { $1 }
            saved["notes"] = notes
        }
        // settings saved before 17 Dec 2026: Claude on the person's plan was a switch of its own, and "connected only" was called "claude"
        if saved["connect"] == nil, saved["claudePlan"] as? Bool == true { saved["connect"] = "claude" }
        if saved["brain"] as? String == "claude" { saved["brain"] = "connected" }
        all.merge(saved) { $1 }
        return (try? JSONDecoder().decode(Config.self, from: JSONSerialization.data(withJSONObject: all))) ?? Config()
    }

    /// Only what differs from the defaults is written, so a default that changes later (a new tip, a new trusted site) still
    /// reaches a settings file saved before it. Until 17 Dec 2026 everything was written, and a file saved once kept the tips of
    /// its day: three tips added after it never reached the planner.
    public func save(_ file: URL) {
        let enc = JSONEncoder()
        guard var mine = (try? JSONSerialization.jsonObject(with: enc.encode(self))) as? [String: Any],
              let base = (try? JSONSerialization.jsonObject(with: enc.encode(Config()))) as? [String: Any] else { return }
        let std = Config().notes
        mine["notes"] = notes.filter { std[$0.key] != $0.value }
        mine = mine.filter { key, value in !(value as AnyObject).isEqual(base[key]) }
        try? JSONSerialization.data(withJSONObject: mine, options: [.prettyPrinted, .sortedKeys]).write(to: file)
    }

    /// The strictest level that matches the app or the site it is showing.
    /// Apps that run whatever is typed into them. Blocked unless `levels` names the app itself, so a settings file saved by an older version is covered too.
    static func runsCode(_ app: String) -> Bool { runsCode.contains { $0.caseInsensitiveCompare(app) == .orderedSame } }
    static let runsCode = ["Terminal", "iTerm", "iTerm2", "Warp", "Ghostty", "kitty", "Alacritty", "Hyper", "Script Editor", "Automator", "Shortcuts"]

    public func level(app: String, host: String?) -> String {
        guard appLimits else { return "normal" }
        let order = ["normal", "ask", "look", "blocked"]
        var best = 0, named = false
        for (key, lvl) in levels where Config.fits(key, app: app, host: host) {
            best = max(best, order.firstIndex(of: lvl) ?? 0)
            named = named || key.caseInsensitiveCompare(app) == .orderedSame
        }
        if !named, Config.runsCode(app) { best = 3 }
        return order[best]
    }
}
