"""Runs a plan step by step: every step passes the safety gate, is timed and is logged."""
import os
import threading
import time
from dataclasses import dataclass

from . import apps as applist
from . import guard
from .screen import ROLES, Fail


class Stop(Exception):
    def __init__(self, status, detail):
        super().__init__(detail)
        self.status, self.detail = status, detail


@dataclass
class Ask:
    what: str  # Click "Send"
    why: str
    place: str = ""  # the site in a browser, else the app

    @property
    def verb(self):
        return guard.verb(self.what, self.why)

    @property
    def always(self):
        return guard.always_key(self.what, self.why, self.place)


NOT_DONE = {"send": "Not sent. It stays as typed: say \"send it\" when you want it sent.", "delete": "Not deleted.", "remove": "Not removed.",
            "post": "Not posted.", "publish": "Not published.", "submit": "Not submitted.", "run": "Not run.", "open": "Not opened.", "type": "Not typed."}


class Agent:
    def __init__(self, config, log, confirm):
        from .screen import Screen
        self.config = config
        self.log = log
        self.confirm = confirm  # (Ask) -> bool, shows the question box
        self.screen = Screen()
        self.said = ""  # the request in hand, in the person's words
        self.remote = False  # an AI app drives this agent: its "send it" is not the person's yes
        self.cancelled = threading.Event()
        self.last_human = lambda: 0.0  # monotonic time of the person's last real key press or click; set by the app
        self.on_target = None  # (rect or None, label, kind) for the overlay
        self.on_result = None
        self.fixed = None  # for tests: a screen to plan and judge against instead of the real one
        self._apps = None
        self._since = 0.0
        self._moved = False

    def apps(self) -> dict:
        if self._apps is None:
            self._apps = applist.installed()
        return self._apps

    def read(self, app=None) -> dict:
        self._moved = False  # a fresh read is what the next steps are planned on, so its ids hold
        if self.fixed:
            self.screen.app, self.screen.host, self.screen.elements = self.fixed["app"], self.fixed.get("site", ""), self.fixed["found"]
            return {k: v for k, v in self.fixed.items() if k != "found"}
        try:
            if app and self.config.level(app, None) == "blocked":
                raise Fail(f"{app} is blocked in Glide's settings")
            r = self.screen.read(app)
            if self.config.level(self.screen.app, self.screen.host) == "blocked":
                what = self.screen.host or self.screen.app
                self.screen.clear()
                raise Fail(f"{what} is blocked in Glide's settings")
            return r
        except Exception as e:
            return {"status": "error", "detail": str(e)}

    def run(self, actions) -> dict:
        self._since = time.monotonic()
        results, status = [], "done"
        for a in actions:
            r = {"do": a.get("do", "?"), "app": self.screen.app}
            t0 = time.monotonic()
            if self.cancelled.is_set():
                status, r["detail"] = "cancelled", "a new request took over"
            elif self.config.stopOnTouch and self.last_human() > self._since:
                status, r["detail"] = "interrupted", "you used the mouse or keyboard, so Glide stopped"
            else:
                try:
                    r.update(self.perform(a))
                except Stop as s:
                    status, r["detail"] = s.status, s.detail
                except Exception as e:
                    status, r["detail"] = "error", str(e)
            r["status"] = "ok" if status == "done" else status
            r["ms"] = int((time.monotonic() - t0) * 1000)
            self.log.write(r)
            results.append(r)
            if self.on_result:
                self.on_result(r)
            if status != "done":
                break
        return {"status": status, "results": results}

    # the gate

    def gate(self, a, what, element=None, focused_role=None, app=None, host=None):
        v = guard.judge(a, element, focused_role, app, host, self.config, self.said)
        place = host or app or ""
        ask = Ask(what, v[1], place)
        # "Send it." is the yes: a request that is only the order for this very step is not asked a second time
        if v[0] == "confirm" and ((not self.remote and guard.orders(self.said, ask.verb)) or (ask.always and ask.always in self.config.alwaysAllow)):
            v = guard.ALLOW
        if v[0] == "deny":
            raise Stop("denied", v[1])
        if v[0] == "confirm":
            self.ask(ask)
        return v

    def ask(self, ask: Ask):
        yes = self.confirm(ask)
        self._since = time.monotonic()  # answering the question is not an interruption
        if not yes:
            raise Stop("declined", NOT_DONE.get(ask.verb, "Okay, left as it was."))

    def element(self, a):
        ref = a.get("id")
        if not ref:
            raise Fail(f"{a.get('do')} needs \"id\", a field or button from the screen list; where there is no field to type into, press keys with {{\"do\":\"key\"}} instead")
        el = self.screen.elements.get(ref)
        if not el:
            raise Fail(f"unknown id {ref}; read the screen again")
        return el

    def _mine(self):
        """Glide's own steps are not the person: what they press and click starts after this moment."""
        self._since = time.monotonic()

    # acting

    def perform(self, a) -> dict:
        kind = a.get("do")
        if self._moved and kind not in ("open_url", "open_app", "ask_user"):
            # what follows acts on the thing just opened, judged as that app and site; ids read before it mean nothing now
            self._moved = False
            self.read()
            self.screen.elements = {}
        s = self.screen
        if kind == "click":
            el = self.element(a)
            self.gate(a, f'Click "{el.label}"', (el.role, el.label, el.secure), app=s.app, host=s.host)
            self._target(el, "click")
            return self._click(el)
        if kind == "type":
            text = a.get("text")
            if text is None:
                raise Fail("type needs \"text\"")
            el = self.element(a)
            v = self.gate(a, f'Type "{text[:60]}" into "{el.label}"', (el.role, el.label, el.secure), app=s.app, host=s.host)
            self._target(el, "type")
            self._type(el, text)
            # text the safety rules questioned stays out of the log
            return {"label": el.label, "role": el.role, "text": text if v == guard.ALLOW else "[withheld]"}
        if kind == "key":
            from . import keys, winput
            chord = a.get("keys", "")
            if not keys.parse(chord):
                raise Fail(f"unknown keys {chord}")
            winput.bring_to_front(s.hwnd)
            if winput.foreground()[1] != s.pid:  # keys go to whatever is in front: only ever to the window that was read and judged
                raise Fail("the window that was read is not in front; read the screen again")
            role, on = self._focused()
            self.gate(a, f"Press {chord}", on, focused_role=role, app=s.app, host=s.host)
            winput.chord(chord)
            self._mine()
            time.sleep(0.25)
            return {"keys": chord}
        if kind == "paste":
            from . import winput
            text = a.get("text")
            if text is None:
                raise Fail("paste needs \"text\"")
            winput.bring_to_front(s.hwnd)
            if winput.foreground()[1] != s.pid:  # ctrl+v goes to whatever is in front: only ever to the window that was read and judged
                raise Fail("the window that was read is not in front; read the screen again")
            role, on = self._focused()
            v = self.gate(a, f'Paste "{text[:60]}"', on, focused_role=role, app=s.app, host=s.host)
            kept = winput.get_clipboard()
            winput.set_clipboard(text, passing=True)
            winput.chord("ctrl+v")
            self._mine()
            time.sleep(0.5)  # a busy app gets to the keystroke late: put back sooner, the person's own clipboard would be pasted
            # shortcut: only plain text on the clipboard is put back afterwards; keep every format once someone loses a copied picture this way
            winput.set_clipboard(kept)
            return {"text": text if v == guard.ALLOW else "[withheld]"}
        if kind == "open_url":
            url = a.get("url", "")
            self.gate(a, f"Open {url}")
            os.startfile(url)
            self._opened()
            return {"url": url}
        if kind == "open_app":
            asked = a.get("name", "")
            installed = self.apps()
            name = applist.find(asked, installed)
            # the name is looked up in the list of apps, never used as a path, so a plan cannot start an arbitrary file
            if not name:
                raise Fail(f"{asked} is not installed on this PC")
            self.gate(dict(a, name=name), f"Open {name}")
            os.startfile(installed[name])
            self._opened()
            return {"name": name}
        if kind == "window":
            import ctypes
            to = a.get("to", "")
            if not s.hwnd:
                raise Fail("no window has been read yet")
            self.gate(a, f"Change the {s.app} window", app=s.app, host=s.host)
            u = ctypes.windll.user32
            if to in ("maximize", "full_screen"):
                u.ShowWindow(s.hwnd, 3)
            elif to in ("restore", "leave_full_screen"):
                u.ShowWindow(s.hwnd, 9)
            elif to == "minimize":
                u.ShowWindow(s.hwnd, 6)
            elif to == "close":
                u.PostMessageW(s.hwnd, 0x10, 0, 0)  # WM_CLOSE: the app asks about unsaved work itself
            else:
                raise Fail("window \"to\" is one of maximize, restore, minimize, close")
            time.sleep(0.4)
            return {"to": to}
        if kind in ("point", "circle"):
            el = self.element(a)  # nothing is touched: the overlay draws round the element
            self._target(el, kind, a.get("text") or el.label)
            return {"label": el.label, "role": el.role}
        if kind == "close_tab":
            el = self.element(a)
            if el.role != "tab" or el.in_web:
                raise Fail(f"{a.get('id')} is not a browser tab: the tabs are the tab lines of the browser's own bar")
            self.gate(a, f"Close the tab {el.label}", app=s.app)
            return self._close_tab(el)
        if kind == "note":
            return {"text": a.get("text", "")}
        if kind == "wait_for":
            time.sleep(1.5)
            return {}
        if kind == "ask_user":
            raise Stop("ask_user", a.get("question", ""))
        raise Fail(f"unknown action {kind}")

    def _target(self, el, kind, label=None):
        if self.on_target:
            self.on_target(self._rect(el), label or el.label, kind)

    @staticmethod
    def _rect(el):
        try:
            r = el.node.c.BoundingRectangle
            return (r.left, r.top, r.right, r.bottom) if r.width() > 0 else None
        except Exception:
            return None

    def _focused(self):
        """The role the screen list would give the element with the keyboard focus, and (role, label, secure) for the gate."""
        try:
            import uiautomation as auto
            from .screen import UiaNode
            n = UiaNode(auto.GetFocusedControl())
            return n.role or None, (n.role, n.name, n.secure)
        except Exception:
            return None, None

    def _check_point(self, x, y, label):
        """Before a real click: the point must be on the window that was read, and what is really there is judged as the click it gets:
        a Buy button or a check that a person is there is refused whatever is switched off, and a commit word is asked about."""
        from . import winput
        root, pid = winput.root_at(x, y)
        if pid != self.screen.pid and pid != os.getpid():  # Glide's own overlay lets clicks through
            raise Fail(f'"{label}" is covered or off screen; read the screen again')
        try:
            import uiautomation as auto
            c = auto.ControlFromPoint(x, y)
            under, role = c.Name or "", ROLES.get(c.ControlTypeName, "")
        except Exception:
            under, role = label, ""
        if under and under != label:
            v = guard.judge({"do": "click"}, (role, under, False), None, None, None, self.config)
            if v[0] == "deny" and role == "statictext":  # plain words there mean the click missed what was meant: aimed again, nothing clicked
                raise Fail(f'the click would land on "{under}", not on "{label}"; click "{label}" by its own id')
            if v[0] == "deny":
                raise Stop("denied", v[1])
            if v[0] == "confirm":
                self.ask(Ask(f'Click "{under}"', v[1], self.screen.app))

    def _click(self, el) -> dict:
        from . import winput
        c = el.node.c
        # UI Automation patterns first: they need no free spot on screen and cannot land on the wrong thing
        # shortcut: Invoke on a classic Win32 button that opens a modal dialog can wait until the dialog closes; move such clicks to a thread if it shows
        for get, act in (("GetInvokePattern", "Invoke"), ("GetTogglePattern", "Toggle"), ("GetSelectionItemPattern", "Select"),
                         ("GetExpandCollapsePattern", None)):
            try:
                p = getattr(c, get)()
                if not p:
                    continue
                if act:
                    getattr(p, act)()
                else:
                    (p.Collapse if p.ExpandCollapseState == 1 else p.Expand)()
                self._mine()
                time.sleep(0.3)
                return {"label": el.label, "role": el.role, "tier": "uia"}
            except Exception:
                continue
        rect = self._rect(el)
        if not rect:
            raise Fail(f'could not press "{el.label}"; read the screen again')
        x, y = (rect[0] + rect[2]) // 2, (rect[1] + rect[3]) // 2
        winput.bring_to_front(self.screen.hwnd)
        self._check_point(x, y, el.label)
        winput.click(x, y)
        self._mine()
        time.sleep(0.3)
        return {"label": el.label, "role": el.role, "tier": "mouse"}

    def _type(self, el, text):
        from . import winput
        c = el.node.c
        if not el.in_web and not el.secure:
            try:  # native fields take the value directly, which is faster
                c.GetValuePattern().SetValue(text)
                if (c.GetValuePattern().Value or "") == text:
                    self._mine()
                    return
            except Exception:
                pass
        winput.bring_to_front(self.screen.hwnd)
        try:
            c.SetFocus()
        except Exception:
            rect = self._rect(el)
            if not rect:
                raise Fail(f'could not put the cursor in "{el.label}"')
            x, y = (rect[0] + rect[2]) // 2, (rect[1] + rect[3]) // 2
            self._check_point(x, y, el.label)
            winput.click(x, y)
        time.sleep(0.1)
        winput.chord("ctrl+a")  # select all, so typing replaces like the direct path does
        # shortcut: a line break typed as a key would press Return, which sends in chat boxes, so it becomes a space
        winput.type_text(text.replace("\r\n", " ").replace("\n", " "))
        self._mine()
        time.sleep(0.2)

    def _close_tab(self, el):
        from . import winput
        c = el.node.c
        try:
            for kid in c.GetChildren():
                if kid.ControlTypeName == "ButtonControl" and "close" in (kid.Name or "").lower():
                    kid.GetInvokePattern().Invoke()
                    self._mine()
                    time.sleep(0.3)
                    return {"label": el.label, "role": "tab", "tier": "uia"}
        except Exception:
            pass
        c.GetSelectionItemPattern().Select()  # a browser whose tabs carry no close button: the tab is chosen, then closed with the key
        time.sleep(0.2)
        winput.chord("ctrl+w")
        self._mine()
        return {"label": el.label, "role": "tab", "tier": "keys"}

    def _opened(self):
        """Waits for whatever was opened to come to the front, then for it to settle."""
        import ctypes
        from . import winput
        def front():
            h = winput.foreground()[0]
            buf = ctypes.create_unicode_buffer(256)
            ctypes.windll.user32.GetWindowTextW(h, buf, 256)
            return h, buf.value
        before = front()
        end = time.monotonic() + 4  # a new window, or a new page title in the browser already in front
        while time.monotonic() < end and front() == before:
            time.sleep(0.05)
        time.sleep(0.6)
        self._mine()
        self._moved = True
