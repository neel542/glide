"""Glide's windows, in tkinter: the type bar, the yes/no question, the settings window and the overlay (glow, pill, ring).
Everything on screen runs on the tkinter thread; requests run on one worker thread. Windows only."""
import ctypes
import os
import queue
import sys
import threading
import tkinter as tk
import traceback
from tkinter import ttk

from . import keystore, winloop, winput
from .act import Agent
from .brain import Brain
from .config import Config, home
from .log import History, Log
from .pilot import Pilot, is_stop
from .recipes import Recipes

KEY = "#ff00fe"  # the overlay's see-through colour
COLOURS = {"thinking_local": "#22d3ee", "thinking_claude": "#a78bfa", "acting": "#22d3ee", "asking": "#f59e0b", "stopped": "#ef4444", "idle": "#22c55e"}
FONT = ("Segoe UI", 12)


def click_through(win: tk.Toplevel):
    """The overlay never takes a click: every click goes to the app under it."""
    win.update_idletasks()
    h = int(win.wm_frame(), 16)
    u = ctypes.windll.user32
    style = u.GetWindowLongW(h, -20)  # GWL_EXSTYLE
    # LAYERED is already set by the see-through colour; TRANSPARENT passes clicks, TOOLWINDOW keeps it off the taskbar, NOACTIVATE off the focus
    u.SetWindowLongW(h, -20, style | 0x80000 | 0x20 | 0x80 | 0x8000000)


class Overlay:
    def __init__(self, root):
        self.w = tk.Toplevel(root)
        self.w.overrideredirect(True)
        self.w.attributes("-topmost", True)
        self.sw, self.sh = root.winfo_screenwidth(), root.winfo_screenheight()
        # shortcut: drawn on the main screen only; span every monitor if people with two screens miss it
        self.w.geometry(f"{self.sw}x{self.sh}+0+0")
        self.w.configure(bg=KEY)
        self.w.attributes("-transparentcolor", KEY)
        self.c = tk.Canvas(self.w, bg=KEY, highlightthickness=0, width=self.sw, height=self.sh)
        self.c.pack()
        click_through(self.w)
        self.w.withdraw()
        self._hide = None

    def show(self, state, text):
        colour = COLOURS.get(state, "#22d3ee")
        self.c.delete("glow", "pill")
        for i, width in enumerate((10, 5, 2)):
            self.c.create_rectangle(i * 3, i * 3, self.sw - i * 3, self.sh - i * 3, outline=colour, width=width, tags="glow")
        if text:
            t = self.c.create_text(self.sw // 2, 64, text=text[:160], fill="white", font=("Segoe UI", 18), width=self.sw * 0.6, tags="pill")
            x0, y0, x1, y1 = self.c.bbox(t)
            r = self.c.create_rectangle(x0 - 24, y0 - 12, x1 + 24, y1 + 12, fill="#111827", outline=colour, width=2, tags="pill")
            self.c.tag_lower(r, t)
        self.w.deiconify()
        self.w.attributes("-topmost", True)
        if self._hide:
            self.w.after_cancel(self._hide)
            self._hide = None
        if state in ("idle", "stopped"):
            self._hide = self.w.after(6000, self.hide)

    def target(self, rect, label, kind):
        self.c.delete("ring")
        if not rect:
            return
        x0, y0, x1, y1 = rect
        pad = 8 if kind != "circle" else 14
        shape = self.c.create_oval if kind == "circle" else self.c.create_rectangle
        shape(x0 - pad, y0 - pad, x1 + pad, y1 + pad, outline="#f59e0b" if kind in ("point", "circle") else "#22d3ee", width=3, tags="ring")

    def hide(self):
        self.c.delete("all")
        self.w.withdraw()


class Bar:
    def __init__(self, root, submit):
        self.w = tk.Toplevel(root)
        self.w.overrideredirect(True)
        self.w.attributes("-topmost", True)
        self.w.configure(bg="#111827", padx=12, pady=10)
        tk.Label(self.w, text="Glide", fg="#22d3ee", bg="#111827", font=("Segoe UI", 12, "bold")).pack(side="left", padx=(0, 10))
        self.entry = tk.Entry(self.w, width=56, font=("Segoe UI", 15), bg="#1f2937", fg="white", insertbackground="white", relief="flat")
        self.entry.pack(side="left", ipady=6)
        self.entry.bind("<Return>", lambda e: submit(self.take()))
        self.entry.bind("<Escape>", lambda e: self.hide())
        self.w.withdraw()

    def take(self):
        text = self.entry.get().strip()
        self.entry.delete(0, "end")
        self.hide()
        return text

    def show(self):
        self.w.update_idletasks()
        x = (self.w.winfo_screenwidth() - self.w.winfo_reqwidth()) // 2
        self.w.geometry(f"+{x}+{self.w.winfo_screenheight() // 6}")
        self.w.deiconify()
        self.w.lift()
        self.w.update_idletasks()
        # tkinter's focus_force alone does not take the keyboard from another app: Windows only lets a process with fresh input do that
        winput.bring_to_front(int(self.w.wm_frame(), 16))
        self.w.focus_force()
        self.entry.focus_set()

    def hide(self):
        self.w.withdraw()

    @property
    def visible(self):
        return self.w.state() != "withdrawn"


class AskBox:
    """The question before anything that sends, deletes, pays or posts. One yes button, named for what it lets happen."""

    def __init__(self, root, ask, answer):
        self.w = tk.Toplevel(root)
        self.w.title("Glide asks")
        self.w.attributes("-topmost", True)
        self.w.configure(padx=20, pady=16)
        self.w.resizable(False, False)
        verb = ask.verb
        tk.Label(self.w, text=f"{ask.what}?", font=("Segoe UI", 14, "bold"), wraplength=420, justify="left").pack(anchor="w")
        tk.Label(self.w, text=ask.why, font=FONT, wraplength=420, justify="left", fg="#374151").pack(anchor="w", pady=(6, 14))
        row = tk.Frame(self.w)
        row.pack(anchor="e")
        done = lambda yes, always=False: (self.w.destroy(), answer(yes, always))  # noqa: E731
        self.no = ttk.Button(row, text="No", command=lambda: done(False))
        self.no.pack(side="right")
        if ask.always:
            ttk.Button(row, text="Always allow here", command=lambda: done(True, True)).pack(side="right", padx=6)
        self.yes = ttk.Button(row, text=f"Yes, {verb} it" if verb != "do" else "Yes, do it", command=lambda: done(True))
        self.yes.pack(side="right", padx=6)
        self.w.protocol("WM_DELETE_WINDOW", lambda: done(False))
        self.w.bind("<Escape>", lambda e: done(False))
        self.w.update_idletasks()
        self.w.geometry(f"+{(self.w.winfo_screenwidth() - self.w.winfo_reqwidth()) // 2}+{self.w.winfo_screenheight() // 3}")
        self.w.focus_force()
        self.no.focus_set()  # Return on a box Glide put up is never a yes by accident


class SettingsWindow:
    SWITCHES = [("askBeforeCommit", "Ask before anything that sends, deletes, pays or posts"),
                ("askBeforeSecrets", "Ask before typing a code or a password into a message"),
                ("blockPasswordFields", "Never type into password fields"),
                ("stopOnTouch", "Stop when I use the mouse or keyboard"),
                ("escapeTwice", "Pressing Escape twice stops Glide"),
                ("askBeforeLinks", "Ask before opening a site nobody named"),
                ("appLimits", "Keep terminals, password managers and banks off limits")]

    def __init__(self, app, first=False):
        self.app = app
        c = app.config
        w = self.w = tk.Toplevel(app.root)
        w.title("Glide settings")
        w.configure(padx=18, pady=14)
        w.resizable(False, False)
        if first:
            tk.Label(w, text="Welcome to Glide. Pick where its thinking happens, then press Save.", font=("Segoe UI", 12, "bold")).grid(row=0, column=0, columnspan=3, sticky="w", pady=(0, 10))
        self.vars = {}
        r = 1

        def row(label, widget):
            nonlocal r
            tk.Label(w, text=label, font=FONT).grid(row=r, column=0, sticky="w", pady=3)
            widget.grid(row=r, column=1, sticky="we", pady=3)
            r += 1

        self.brain = tk.StringVar(value={"auto": "This PC first, Claude when needed", "local": "This PC only", "claude": "Claude only"}[c.brain])
        row("Brain", ttk.Combobox(w, textvariable=self.brain, state="readonly", width=40,
                                  values=["This PC first, Claude when needed", "This PC only", "Claude only"]))
        self.url = tk.StringVar(value=c.localURL)
        row("Local model server", ttk.Entry(w, textvariable=self.url, width=42))
        self.model = tk.StringVar(value=c.plannerModel)
        row("Local model (empty: the loaded one)", ttk.Entry(w, textvariable=self.model, width=42))
        self.found = tk.Label(w, text="", font=("Segoe UI", 10), fg="#374151")
        ttk.Button(w, text="Check the server", command=self.check).grid(row=r, column=1, sticky="w")
        r += 1
        self.found.grid(row=r, column=0, columnspan=2, sticky="w")
        r += 1
        self.claude = tk.StringVar(value=c.claudeModel)
        row("Claude model", ttk.Entry(w, textvariable=self.claude, width=42))
        self.key_label = tk.Label(w, font=FONT)
        keys_row = tk.Frame(w)
        ttk.Button(keys_row, text="Set Claude API key", command=self.set_key).pack(side="left")
        ttk.Button(keys_row, text="Remove key", command=lambda: (keystore.save(None), self.show_key())).pack(side="left", padx=6)
        row("Claude API key", keys_row)
        self.key_label.grid(row=r, column=1, sticky="w")
        r += 1
        self.show_key()
        self.shortcut = tk.StringVar(value=c.shortcut)
        row("Shortcut", ttk.Entry(w, textvariable=self.shortcut, width=42))
        tk.Label(w, text="Safety", font=("Segoe UI", 12, "bold")).grid(row=r, column=0, sticky="w", pady=(12, 2))
        r += 1
        for name, text in self.SWITCHES:
            v = tk.BooleanVar(value=getattr(c, name))
            self.vars[name] = v
            ttk.Checkbutton(w, text=text, variable=v).grid(row=r, column=0, columnspan=2, sticky="w")
            r += 1
        tk.Label(w, text="Glide never buys or pays, even after a yes, and never clicks a check that you are human.", font=("Segoe UI", 10),
                 fg="#374151").grid(row=r, column=0, columnspan=2, sticky="w", pady=(6, 0))
        r += 1
        self.note = tk.Label(w, text="", font=("Segoe UI", 10), fg="#b91c1c")
        self.note.grid(row=r, column=0, columnspan=2, sticky="w")
        r += 1
        bottom = tk.Frame(w)
        bottom.grid(row=r, column=0, columnspan=2, sticky="we", pady=(10, 0))
        ttk.Button(bottom, text="Save", command=self.save).pack(side="right")
        ttk.Button(bottom, text="Open Glide's folder", command=lambda: os.startfile(str(home()))).pack(side="left")
        w.attributes("-topmost", True)
        w.focus_force()

    def show_key(self):
        self.key_label.config(text="A key is saved in Windows Credential Manager." if keystore.read() else "No key saved.")

    def set_key(self):
        d = tk.Toplevel(self.w)
        d.title("Claude API key")
        d.configure(padx=16, pady=12)
        d.attributes("-topmost", True)
        tk.Label(d, text="Paste your Claude API key. It is kept in Windows Credential Manager, never in a file.", font=FONT, wraplength=380).pack(anchor="w")
        e = ttk.Entry(d, show="*", width=48)
        e.pack(pady=8)
        e.focus_set()

        def ok():
            good = keystore.save(e.get().strip())
            d.destroy()
            self.show_key()
            if not good:
                self.note.config(text="Windows did not save the key.")
        ttk.Button(d, text="Save key", command=ok).pack(anchor="e")
        e.bind("<Return>", lambda _: ok())

    def check(self):
        b = Brain(Config(localURL=self.url.get().strip()))
        try:
            b.local_url("")
            found = b.models()
        except Exception as e:
            found, self.found["text"] = [], str(e)
        self.found.config(text=("Models: " + ", ".join(found[:6])) if found else "No model answered at that address. Is LM Studio running?")

    def save(self):
        c = self.app.config
        c.brain = {"This PC first, Claude when needed": "auto", "This PC only": "local", "Claude only": "claude"}[self.brain.get()]
        c.localURL, c.plannerModel, c.claudeModel = self.url.get().strip(), self.model.get().strip(), self.claude.get().strip() or c.claudeModel
        for name, v in self.vars.items():
            setattr(c, name, v.get())
        changed = self.shortcut.get().strip().lower() != c.shortcut
        c.shortcut = self.shortcut.get().strip().lower()
        c.save(home() / "config.json")
        self.app.brain._model = ""
        if changed:
            self.app.loop.set_shortcut(c.shortcut)
            self.w.after(400, self._check_shortcut)
        else:
            self.w.destroy()

    def _check_shortcut(self):
        if self.app.loop.hotkey_ok:
            self.w.destroy()
        else:
            self.note.config(text=f"{self.app.config.shortcut} could not be used. Pick one with alt, ctrl or win, such as alt+7.")


class App:
    def __init__(self, root: tk.Tk):
        self.root = root
        root.withdraw()
        folder = home()
        first = not (folder / "config.json").exists()
        self.config = Config.load(folder / "config.json")
        if first:
            self.config.save(folder / "config.json")
        log = Log(folder / "log")
        self.history = History(folder / "history.jsonl")
        self.ui = queue.Queue()  # things the worker asks the window thread to do
        self.work = queue.Queue()
        self.agent = Agent(self.config, log, self.confirm)
        self.brain = Brain(self.config, apps=list(self.agent.apps()))
        self.pilot = Pilot(self.agent, self.brain, Recipes(folder / "recipes.json"), log, self.history, folder / "memory.txt")
        self.pilot.api_key = keystore.read
        self.pilot.on_state = lambda s, t: self.ui.put(lambda: self.overlay.show(s, t))
        self.agent.on_target = lambda rect, label, kind: self.ui.put(lambda: self.overlay.target(rect, label, kind))
        self.overlay = Overlay(root)
        self.bar = Bar(root, self.submit)
        self.ask_box = None
        self.last = None  # the last request's result, for the live test
        self.done = threading.Event()
        self.loop = winloop.Loop(self.config.shortcut)
        self.loop.start()
        self.agent.last_human = lambda: self.loop.last_human
        threading.Thread(target=self._worker, name="glide-worker", daemon=True).start()
        root.after(50, self._poll)
        if first:
            SettingsWindow(self, first=True)

    def _poll(self):
        while not self.loop.events.empty():
            e = self.loop.events.get()
            if e in ("hotkey", "tray_bar"):
                h, _ = winput.foreground()
                if h and not winput.is_own(h):
                    self.agent.screen.fallback = h  # read that window, not Glide's own bar
                self.bar.hide() if self.bar.visible and e == "hotkey" else self.bar.show()
            elif e == "escape2" and self.config.escapeTwice:
                self.pilot.cancel()
            elif e == "tray_settings":
                SettingsWindow(self)
            elif e == "tray_quit":
                self.loop.stop()
                self.root.destroy()
                return
        while not self.ui.empty():
            self.ui.get()()
        self.root.after(50, self._poll)

    def submit(self, text):
        if not text:
            return
        if is_stop(text):
            self.pilot.cancel()
            return
        if not self.done.is_set() and self.pilot._began:
            self.pilot.cancel()  # a new request replaces the one in hand
        self.done.clear()
        self.work.put(text)

    def _worker(self):
        import uiautomation as auto
        with auto.UIAutomationInitializerInThread():
            while True:
                text = self.work.get()
                try:
                    winput.bring_to_front(self.agent.screen.fallback)
                    self.last = self.pilot.handle(text)
                except Exception as e:  # a bug must not end the worker: it is said, logged, and the next request works
                    if sys.stderr:  # a windowed Glide.exe has nowhere to print
                        traceback.print_exc()
                    self.agent.log.write({"do": "crash", "detail": repr(e)})
                    self.last = {"status": "error", "say": f"Something went wrong: {e}"}
                    self.ui.put(lambda: self.overlay.show("stopped", self.last["say"]))
                self.done.set()

    def confirm(self, ask) -> bool:
        """Called on the worker thread: shows the question on the window thread and waits for the answer."""
        got, answer = threading.Event(), {}

        def answered(yes, always):
            answer["yes"] = yes
            if always and ask.always and ask.always not in self.config.alwaysAllow:
                self.config.alwaysAllow.append(ask.always)
                self.config.save(home() / "config.json")
            self.ask_box = None
            got.set()

        def show():
            self.overlay.show("asking", f"{ask.what}?")
            self.ask_box = AskBox(self.root, ask, answered)
        self.ui.put(show)
        got.wait(300)  # five minutes with no answer is a no
        return answer.get("yes", False)
