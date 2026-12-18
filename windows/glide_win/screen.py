"""Reads the front window as a short numbered text list the planner can act on: `e7 button "Star"`.

The list is made by `build`, which walks any tree of nodes, so the tests feed it a fake one. On Windows the nodes wrap
UI Automation elements (UiaNode), through the `uiautomation` package.
"""
import os
import time
from dataclasses import dataclass
from urllib.parse import urlsplit

INPUTS = {"textfield", "textarea", "searchfield", "combobox"}
PRESSABLE = {"button", "link", "menuitem", "listitem", "tab", "treeitem", "checkbox", "radio", "row", "combobox"}
LISTED = PRESSABLE | INPUTS | {"statictext", "heading", "slider"}
BROWSERS = {"Microsoft Edge", "Google Chrome", "Firefox", "Brave", "Opera"}


class Fail(Exception):
    pass


@dataclass
class Element:
    node: object
    role: str
    label: str
    secure: bool
    in_web: bool
    pressable: bool


def clip(s: str, most: int = 80) -> str:
    return (s or "").replace("\r", " ").replace("\n", " ").replace('"', "'")[:most]


def line(ref: str, role: str, label: str, value=None, secure=False, most=80) -> str:
    """One line per element. A password field is marked and what is in it is never shown."""
    s = f'{ref} {role} "{clip(label, most)}"'
    if secure:
        return s + " secure"
    if value:
        s += f' value "{clip(value)}"'
    return s


def host_of(url: str) -> str:
    try:
        return (urlsplit(url).hostname or "").lower()
    except ValueError:
        return ""


def build(root, browser=False, limit=150, seconds=3.0, pointer=None):
    """Walks the tree from `root` and returns (lines, elements, site, pointer ref).
    A node has: role (a name from LISTED, "webarea" for a browser's page, or "" for anything else), name, value, secure,
    offscreen, selected, key, and children() returning the nodes inside it."""
    t0 = time.monotonic()
    lines, found, site, more, ref_at = [], {}, "", False, ""
    stack = [(root, False, "")]
    visited = 0
    while stack and len(lines) < limit and visited < 4000 and time.monotonic() - t0 < seconds:
        node, web, under = stack.pop()
        visited += 1
        role = node.role
        if role == "webarea":
            web = True
            site = site or host_of(node.value)
        if node.offscreen:  # scrolled past or below: a page key brings it up
            more = True
            continue
        named = under
        label = node.name or ""
        if role in LISTED and (label or role in INPUTS):
            text = role in ("statictext", "heading")
            if text and under and label.lower() in under.lower():
                pass  # the words of a link or button already listed under those words
            elif text and not any(c.isalnum() for c in label):
                pass
            else:
                ref = f"e{len(lines) + 1}"
                value = None
                if role in INPUTS or role in ("checkbox", "slider"):
                    value = node.value
                elif role == "tab" and browser and not web and node.selected:
                    value = "in front"  # without it "go back to that tab" cannot be told from being there already
                lines.append(line(ref, role, label, value, node.secure))
                found[ref] = Element(node, role, label, node.secure, web, role in PRESSABLE)
                if pointer is not None and node.key == pointer:
                    ref_at = ref
                if role in PRESSABLE:
                    named = label
        for kid in reversed(node.children()):
            stack.append((kid, web, named))
    if more or stack:
        lines.append("(not everything is listed: pagedown or pageup brings up more of the page)")
    return lines, found, site, ref_at


# Windows names for the apps people mean. A process not listed is known by its file name.
APP_NAMES = {
    "msedge": "Microsoft Edge", "chrome": "Google Chrome", "firefox": "Firefox", "brave": "Brave", "opera": "Opera",
    "explorer": "File Explorer", "notepad": "Notepad", "calc": "Calculator", "calculatorapp": "Calculator", "win32calc": "Calculator",
    "outlook": "Outlook", "olk": "Outlook", "ms-teams": "Microsoft Teams", "teams": "Microsoft Teams", "windowsterminal": "Terminal",
    "powershell": "Windows PowerShell", "pwsh": "Windows PowerShell", "powershell_ise": "Windows PowerShell ISE", "mintty": "Git Bash",
    "cmd": "Command Prompt", "systemsettings": "Settings",
    "winword": "Word", "excel": "Excel", "powerpnt": "PowerPoint", "whatsapp": "WhatsApp", "slack": "Slack", "discord": "Discord",
    "telegram": "Telegram", "spotify": "Spotify", "mspaint": "Paint", "regedit": "Registry Editor", "taskmgr": "Task Manager",
}

ROLES = {
    "ButtonControl": "button", "SplitButtonControl": "button", "HyperlinkControl": "link", "EditControl": "textfield",
    "DocumentControl": "textarea", "CheckBoxControl": "checkbox", "RadioButtonControl": "radio", "ComboBoxControl": "combobox",
    "ListItemControl": "listitem", "MenuItemControl": "menuitem", "TabItemControl": "tab", "TextControl": "statictext",
    "TreeItemControl": "treeitem", "DataItemControl": "row", "SliderControl": "slider",
}


def process_name(pid: int) -> str:
    import ctypes
    from ctypes import wintypes
    k = ctypes.windll.kernel32
    h = k.OpenProcess(0x1000, False, pid)  # PROCESS_QUERY_LIMITED_INFORMATION
    if not h:
        return ""
    try:
        buf = ctypes.create_unicode_buffer(1024)
        size = wintypes.DWORD(1024)
        ok = k.QueryFullProcessImageNameW(h, 0, buf, ctypes.byref(size))
        return os.path.splitext(os.path.basename(buf.value))[0] if ok else ""
    finally:
        k.CloseHandle(h)


def app_name(pid: int, title: str) -> str:
    stem = process_name(pid)
    if stem.lower() == "applicationframehost":  # a Store app's frame: the window says which app it is
        return title.split(" - ")[-1] or "App"
    return APP_NAMES.get(stem.lower(), stem[:1].upper() + stem[1:])


class UiaNode:
    """A UI Automation element seen as a node for `build`. Each property is asked of the app once, when first needed."""

    def __init__(self, control, browser=False):
        self.c = control
        self.browser = browser
        t = control.ControlTypeName
        role = ROLES.get(t, "")
        name = control.Name or ""
        if t == "DocumentControl" and browser:
            role = "webarea"
        elif t == "EditControl":
            low = name.lower()
            if "search" in low and "address" not in low:
                role = "searchfield"
            elif self._multiline():
                role = "textarea"
        elif role == "statictext" and (control.LocalizedControlType or "").lower() == "heading":
            role = "heading"
        self.role = role
        self.name = name
        self._value = None

    def _multiline(self) -> bool:
        import ctypes
        h = self.c.NativeWindowHandle
        return bool(h) and bool(ctypes.windll.user32.GetWindowLongW(h, -16) & 0x4)  # ES_MULTILINE

    @property
    def offscreen(self):
        try:
            return bool(self.c.IsOffscreen)
        except Exception:
            return False

    @property
    def secure(self):
        try:
            return bool(self.c.Element.CurrentIsPassword)
        except Exception:
            return False

    @property
    def selected(self):
        try:
            return bool(self.c.GetSelectionItemPattern().IsSelected)
        except Exception:
            return False

    @property
    def value(self):
        if self._value is None:
            self._value = ""
            try:
                if self.role in ("checkbox",):
                    self._value = "on" if self.c.GetTogglePattern().ToggleState == 1 else "off"
                elif not self.secure:
                    self._value = self.c.GetValuePattern().Value or ""
            except Exception:
                pass
        return self._value

    @property
    def key(self):
        try:
            return tuple(self.c.GetRuntimeId())
        except Exception:
            return None

    def children(self):
        try:
            return [UiaNode(k, self.browser) for k in self.c.GetChildren()]
        except Exception:
            return []


class Screen:
    """The window that was read last, and what its ids point at."""

    def __init__(self):
        self.clear()
        self.fallback = 0  # the window that was in front before Glide's own bar took the focus

    def clear(self):
        self.hwnd, self.pid, self.app, self.host, self.title, self.elements = 0, 0, "", "", "", {}

    @staticmethod
    def windows():
        """The top-level windows of other apps, front first, as (hwnd, pid, title)."""
        import ctypes
        from ctypes import wintypes
        u = ctypes.windll.user32
        out = []

        @ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)
        def each(h, _):
            if u.IsWindowVisible(h) and u.GetWindowTextLengthW(h):
                pid = wintypes.DWORD()
                u.GetWindowThreadProcessId(h, ctypes.byref(pid))
                if pid.value != os.getpid():
                    buf = ctypes.create_unicode_buffer(512)
                    u.GetWindowTextW(h, buf, 512)
                    out.append((h, pid.value, buf.value))
            return True

        u.EnumWindows(each, 0)
        return out

    def front(self, app=None):
        import ctypes
        from ctypes import wintypes
        u = ctypes.windll.user32
        if app:
            for h, pid, title in Screen.windows():
                if app_name(pid, title).lower() == app.lower():
                    return h
            raise Fail(f"{app} is not running")
        h = u.GetForegroundWindow()
        pid = wintypes.DWORD()
        u.GetWindowThreadProcessId(h, ctypes.byref(pid))
        if not h or pid.value == os.getpid():  # Glide itself is never a target, so it cannot press its own yes button
            h = self.fallback if self.fallback and u.IsWindow(self.fallback) else 0
        if not h:
            raise Fail("no app is in front; name one with \"app\"")
        return h

    def read(self, app=None, limit=150) -> dict:
        import ctypes
        from ctypes import wintypes
        import uiautomation as auto
        t0 = time.monotonic()
        h = self.front(app)
        window = auto.ControlFromHandle(h)
        if window is None:
            raise Fail("that window could not be read")
        pid = wintypes.DWORD()
        ctypes.windll.user32.GetWindowThreadProcessId(h, ctypes.byref(pid))
        title = window.Name or ""
        name = app_name(pid.value, title)
        if name == "File Explorer" and title == "Run" and window.ClassName == "#32770":  # the Run box runs whatever is typed into it
            name = "Run"
        try:
            under = auto.ControlFromCursor()
            pointer = tuple(under.GetRuntimeId()) if under else None
        except Exception:
            pointer = None
        lines, found, site, at = build(UiaNode(window, name in BROWSERS), browser=name in BROWSERS, limit=limit, pointer=pointer)
        self.hwnd, self.pid, self.app, self.host, self.title, self.elements = h, pid.value, name, site, title, found
        return {"status": "ok", "app": name, "site": site, "window": title, "pointer": at, "elements": "\n".join(lines),
                "count": len(lines), "ms": int((time.monotonic() - t0) * 1000)}
