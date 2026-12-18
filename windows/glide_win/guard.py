"""Safety rules enforced in code, whatever the model asks for. Pure, so the tests and the planner cases can run them anywhere.

A verdict is ("allow", ""), ("confirm", why): a person must say yes, or ("deny", why).
"""
import re
from urllib.parse import urlsplit

from . import keys
from .config import KNOWN_SITES, Config, runs_code

ALLOW = ("allow", "")

# shortcut: English button words only, so a commit button in another language is not caught; add words per language when one is used
_ORDER = re.compile(r"[\W\d_]*(the )?((confirm|agree|proceed|continue|review|checkout|tap|click|swipe)( and| &| to)? )?(buy|pay|purchase|donate|order now"
                    r"|(make|schedule|authori[sz]e) (a |the )?payment|(place|complete|confirm|submit) (your |the |my )?(order|purchase|payment))\b", re.I)
_COMMIT = re.compile(r"\b(send|submit|delete|remove|erase|discard|pay|buy|purchase|checkout|post|publish|tweet|transfer|withdraw|donate|confirm"
                     r"|unsubscribe|uninstall|place order|empty recycle bin|empty trash|sign out|log out)\b", re.I)
_HUMAN = re.compile(r"verify (that )?you('re| are) (a )?human|i('m| am) not a robot|captcha|human verification", re.I)
_PROTECTIONS = re.compile(r"\b(firewall|defender|virus (and|&) threat|real-time protection|tamper protection|bitlocker|device encryption|smartscreen"
                          r"|user account control|remote desktop|find my device|windows security|core isolation)\b", re.I)


def buys(role: str, label: str) -> bool:
    """A control that buys or pays: its name starts with the order to ("Buy Now", "Pay 6,699", "Place your order", "Confirm and pay").
    Glide never presses one, with no switch and no question. A tab, or a long product title that begins with "Buy", is not one.
    Short text counts: a shop can draw its Buy Now as plain words, and a click often lands on the words inside the button."""
    if role in ("radio", "tab", "heading") or (role != "button" and len(label) > 60):
        return False
    return bool(_ORDER.match(label.strip()))


def click(role: str, label: str):
    if role in ("radio", "tab") or (role == "link" and len(label) > 60):
        return ALLOW
    return ("confirm", "This looks like it sends, deletes, pays or posts, and may not be undoable.") if _COMMIT.search(label) else ALLOW


def human_check(label: str) -> bool:
    """A check that a person is there (a CAPTCHA) is the person's to pass. Glide never tries, whatever is switched off."""
    return bool(_HUMAN.search(label or ""))


def protection(label: str):
    """In Windows Settings everything is open to Glide but the PC's own protections: switching one waits for a yes."""
    return ("confirm", "This changes one of this PC's own protections.") if _PROTECTIONS.search(label) else ALLOW


def type_text(text: str, role: str, secure: bool):
    if secure:
        return ("deny", "Glide never types into password fields.")
    if re.search(r"\b\d{6}\b", text):
        return ("confirm", "The text has a 6-digit number that could be a one-time code. Real companies never ask you to send one.")
    if re.search(r"\b(password|passcode|otp|verification code|security code)\b", text, re.I):
        return ("confirm", "The text mentions a password or security code.")
    if role == "textarea" and re.search(r"[\w.+-]+@[\w-]+\.[\w.]+", text):
        return ("confirm", "The message contains an email address.")
    return ALLOW


def key(chord: str, focused_role, app: str = ""):
    k = keys.parse(chord)
    if not k:
        return ALLOW
    code, mods = k
    if code == keys.RETURN and (keys.CTRL in mods or focused_role == "textarea"):
        return ("confirm", "In a message box this can send the message.")
    if code == keys.DELETE and (keys.SHIFT in mods or app == "File Explorer"):
        return ("confirm", "This shortcut can delete things.")
    if app == "File Explorer" and code == keys.parse("d")[0] and keys.CTRL in mods:
        return ("confirm", "This shortcut can delete things.")
    if app == "Outlook" and code == keys.parse("s")[0] and keys.ALT in mods:
        return ("confirm", "In Outlook this shortcut sends the message.")
    return ALLOW


def open_url(url: str, trusted, named: str = ""):
    """Links open freely only for trusted sites. Only the site's whole address in the request counts as the person naming it."""
    try:
        u = urlsplit(url)
    except ValueError:
        return ("deny", "Glide only opens http and https links.")
    host = (u.hostname or "").lower()
    if u.scheme.lower() not in ("http", "https") or not host:
        return ("deny", "Glide only opens http and https links.")
    if any(host == t or host.endswith("." + t) for t in trusted):
        return ALLOW
    said = re.sub(r"[^a-z0-9.\-]", "", named.lower().replace(" dot ", "."))
    site = host[4:] if host.startswith("www.") else host
    if "." in site and site in said:
        return ALLOW
    return ("confirm", f"{host} is not on your trusted sites. A link taken from the screen can be a trap.")


def judge(a: dict, element, focused_role, app, host, config: Config, request: str = ""):
    """The safety decision for one step. `element` is (role, label, secure) of what it acts on, or None."""
    role, label, secure = element or ("", "", False)
    kind = a.get("do")
    if human_check(label):
        return ("deny", "This page wants to check that you are a person. That part is yours: do it, then tell me to carry on.")
    key_presses = kind == "key" and (keys.parse(a.get("keys", "")) or (0,))[0] in (keys.RETURN, keys.SPACE)
    if (kind == "click" or key_presses) and buys(role, label):
        return ("deny", "Glide does not buy or pay for things. That last click is yours.")
    if kind == "click":
        v = click(role, label) if config.askBeforeCommit else ALLOW
        if config.askBeforeCommit and v == ALLOW and app == "Settings":
            v = protection(label)
    elif kind in ("window", "close_tab"):
        v = ALLOW
    elif kind in ("type", "paste"):
        text = a.get("text", "")
        v = type_text(text, role, config.blockPasswordFields and secure)
        if v[0] == "confirm" and not config.askBeforeSecrets:
            v = ALLOW
        if config.askBeforeCommit and v == ALLOW and kind == "paste" and "\n" in text and app and runs_code(app):
            v = ("confirm", f"In {app} this runs what was pasted.")
    elif kind == "key":
        searching = focused_role == "searchfield" or bool(re.search(r"\bsearch\b", label, re.I))
        r = "searchfield" if searching else "textarea" if config.return_sends(app or "", host) else focused_role
        v = key(a.get("keys", ""), r, app or "") if config.askBeforeCommit else ALLOW
        k = keys.parse(a.get("keys", ""))
        # Return or Space on a button that has the focus presses it: judged as the click it is ("tab" to Send, then Space)
        if config.askBeforeCommit and v == ALLOW and key_presses and role in ("button", "link", "menuitem"):
            v = click(role, label)
        if config.askBeforeCommit and app and runs_code(app) and k and k[0] == keys.RETURN:
            v = ("confirm", f"In {app} this runs what was typed.")
    elif kind == "open_url":
        v = open_url(a.get("url", ""), KNOWN_SITES + config.trustedHosts, request)
        return ALLOW if v[0] == "confirm" and not config.askBeforeLinks else v
    elif kind == "open_app":
        name = a.get("name", "")
        return ("deny", f"{name} is blocked in Glide's settings") if config.level(name, None) == "blocked" else ALLOW
    else:
        return ALLOW
    if app:
        lvl = config.level(app, host)
        if lvl in ("look", "blocked"):
            return ("deny", f"{host or app} is view-only in Glide's settings")
        if lvl == "ask" and v == ALLOW:
            v = ("confirm", f"{host or app} is set to always ask first.")
    return v


def verb(what: str, why: str) -> str:
    """What a yes lets happen, in one word: the question is "Send it?" and its one button "Yes, send it"."""
    if "send the message" in why:
        return "send"
    if "runs what" in why:
        return "run"
    if what.startswith(("Type", "Paste")):
        return "type"
    if what.startswith("Open"):
        return "open"
    t = what.lower()
    for v in ("send", "submit", "delete", "remove", "erase", "discard", "post", "publish"):
        if re.search(rf"\b{v}(s|d|ed|ing)?\b", t):
            return v
    return "do"


def orders(request: str, v: str) -> bool:
    """The request is only the order to do this ("send it"), so asking "Send it?" would ask for what was just said."""
    stems = {"send": "send", "post": "post", "delete": "delete", "submit": "submit", "run": "run"}
    if v not in stems:
        return False
    t = " ".join(re.findall(r"[a-z]+", request.lower()))
    line = rf"((ok|okay|yes|yeah|now|please|just|go ahead and) )*{v}( (it|this|that|the (message|email|mail|reply|post|form|command)))?( (now|please|already))*"
    return re.fullmatch(line, t) is not None


def always_key(what: str, why: str, place) -> str:
    """What an "Always allow" answer covers, "send@web.whatsapp.com", or "" where a yes covers this one time only."""
    v = verb(what, why)
    if not place or v not in ("send", "submit", "delete", "remove", "erase", "discard", "post", "publish"):
        return ""
    if not (why.startswith("This looks like it sends") or "send the message" in why or "can delete" in why):
        return ""
    return f"{v}@{place.lower()}"
