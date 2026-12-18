"""Settings the user can change, kept in config.json in Glide's own folder. Missing keys fall back to these defaults."""
import json
import os
from dataclasses import asdict, dataclass, field, fields
from pathlib import Path


def home() -> Path:
    """Glide's folder: %APPDATA%\\Glide on Windows. GLIDE_HOME moves it (the live test uses a temporary one)."""
    if os.environ.get("GLIDE_HOME"):
        p = Path(os.environ["GLIDE_HOME"])
    elif os.environ.get("APPDATA"):
        p = Path(os.environ["APPDATA"]) / "Glide"
    else:
        p = Path.home() / ".glide"
    p.mkdir(parents=True, exist_ok=True)
    return p


# Well-known sites nobody needs to be asked about, on top of the person's own list. Whole domains, so a look-alike still asks.
KNOWN_SITES = [
    "whatsapp.com", "twitter.com", "gmail.com", "zoom.us", "canva.com", "reddit.com", "microsoft.com", "office.com", "live.com", "outlook.com",
    "bing.com", "duckduckgo.com", "openai.com", "anthropic.com", "figma.com", "dropbox.com", "spotify.com", "netflix.com", "telegram.org",
    "discord.com", "twitch.tv", "pinterest.com", "medium.com", "stackoverflow.com", "tiktok.com", "threads.com", "quora.com",
    "yahoo.com", "nytimes.com", "bbc.com", "bbc.co.uk", "imdb.com", "airtable.com", "asana.com", "trello.com", "calendly.com", "vimeo.com",
    "booking.com", "airbnb.com", "skyscanner.com", "makemytrip.com", "flipkart.com", "zomato.com", "swiggy.com", "blinkit.com",
    "sheets.new", "docs.new", "slides.new",
]

# Apps that run whatever is typed into them. Blocked unless `levels` names the app itself.
RUNS_CODE = ["Terminal", "Windows Terminal", "Windows PowerShell", "PowerShell", "Windows PowerShell ISE", "Command Prompt", "Git Bash", "Run",
             "Registry Editor", "Task Scheduler"]


def runs_code(app: str) -> bool:
    return any(a.lower() == (app or "").lower() for a in RUNS_CODE)


@dataclass
class Config:
    # auto: local model first, Claude for what it cannot do. local: never call Claude. claude: Claude plans everything.
    brain: str = "auto"
    # Safety switches, all on by default except askBeforeLinks, as on the Mac.
    askBeforeCommit: bool = True
    askBeforeSecrets: bool = True
    blockPasswordFields: bool = True
    askBeforeLinks: bool = False
    appLimits: bool = True
    stopOnTouch: bool = True
    # Pressing Escape twice quickly stops a task. The Mac has this with no switch; here it is one, on.
    escapeTwice: bool = True
    shortcut: str = "alt+7"
    localURL: str = "http://localhost:1234"
    # Empty: ask the local server which model it has loaded.
    plannerModel: str = ""
    claudeModel: str = "claude-opus-5-5"
    notes: dict = field(default_factory=lambda: {
        "Microsoft Edge": "ctrl+l focuses the address bar, ctrl+t new tab, ctrl+w close tab, ctrl+shift+t reopen tab. To search the web use open_url with https://www.google.com/search?q=words+joined+by+plus.",
        "Google Chrome": "ctrl+l focuses the address bar, ctrl+t new tab, ctrl+w close tab, ctrl+shift+t reopen tab. To search the web use open_url with https://www.google.com/search?q=words+joined+by+plus.",
        "File Explorer": "ctrl+l focuses the path bar (type a folder path there, then Return), ctrl+n new window, ctrl+shift+n new folder, F2 renames the selected item.",
        "Notepad": "ctrl+n new tab or file, ctrl+s save.",
        "Calculator": "Calculator takes typed keys: for a sum, paste it whole with = at the end (12+7=) instead of clicking its buttons. Escape clears it.",
        "Outlook": "ctrl+n new message, ctrl+r reply, ctrl+enter sends (always ask_user first).",
        "youtube.com": "On a video page these keys work without a click: k plays or pauses, f full screen, m mutes, j and l jump 10 seconds back and forward, shift+n next video. A video opens by clicking its title link in the list.",
    })
    trustedHosts: list = field(default_factory=lambda: [
        "google.com", "youtube.com", "wikipedia.org", "amazon.com", "amazon.in", "github.com", "apple.com", "linkedin.com",
        "x.com", "instagram.com", "facebook.com", "claude.ai", "chatgpt.com", "notion.so", "slack.com",
    ])
    # What the person answered "Always allow" to: "send@web.whatsapp.com".
    alwaysAllow: list = field(default_factory=list)
    # App name or site to a level. ask: confirm every action. look: read only. blocked: not even read.
    levels: dict = field(default_factory=lambda: {
        "Windows PowerShell": "blocked", "Command Prompt": "blocked", "Terminal": "blocked", "Credential Manager": "blocked",
        "1Password": "blocked", "Bitwarden": "blocked", "KeePass": "blocked",
        "paypal.com": "look", "hdfcbank.com": "look", "icicibank.com": "look", "onlinesbi.sbi": "look", "axisbank.com": "look", "kotak.com": "look",
    })
    # Apps and sites where pressing Return sends a message.
    returnSends: list = field(default_factory=lambda: [
        "WhatsApp", "Slack", "Telegram", "Discord", "Signal", "Microsoft Teams", "Messenger",
        "web.whatsapp.com", "mail.google.com", "app.slack.com", "messenger.com", "instagram.com", "x.com", "linkedin.com",
        "facebook.com", "teams.microsoft.com", "discord.com", "outlook.live.com", "outlook.office.com", "sellercentral.amazon",
    ])

    @staticmethod
    def fits(key: str, app: str, host) -> bool:
        k = key.lower()
        if k == (app or "").lower():
            return True
        return bool(host) and (host == k or host.endswith("." + k) or host.startswith(k + "."))

    def return_sends(self, app: str, host) -> bool:
        return any(Config.fits(k, app, host) for k in self.returnSends)

    def level(self, app: str, host) -> str:
        """The strictest level that matches the app or the site it is showing."""
        if not self.appLimits:
            return "normal"
        order = ["normal", "ask", "look", "blocked"]
        best, named = 0, False
        for key, lvl in self.levels.items():
            if Config.fits(key, app, host):
                best = max(best, order.index(lvl) if lvl in order else 0)
                named = named or key.lower() == (app or "").lower()
        if not named and runs_code(app):
            best = 3
        return order[best]

    @staticmethod
    def load(path: Path) -> "Config":
        c = Config()
        try:
            saved = json.loads(Path(path).read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return c
        known = {f.name: f for f in fields(Config)}
        for k, v in saved.items():
            # a value of the wrong kind (a hand edit gone wrong) keeps the default
            if k in known and type(v) is type(getattr(c, k)):
                setattr(c, k, v)
        return c

    def save(self, path: Path):
        Path(path).write_text(json.dumps(asdict(self), indent=2, sort_keys=True), encoding="utf-8")
