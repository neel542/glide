"""Runs Glide for real on a Windows desktop, with a stub planner that returns fixed plans. Windows only: it presses keys,
opens Notepad and Calculator and takes screenshots, so run it on a test machine (the GitHub job), never on a PC someone is using.

    python windows/tests/live_windows.py

Prints one line per check and exits 1 if any failed. Screenshots go to windows/docs/shots/.
"""
import faulthandler
import json
import os
import re
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

if sys.platform != "win32":
    sys.exit("live_windows.py runs on Windows only.")

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
SHOTS = HERE.parent / "docs" / "shots"
LINE = "Glide typed this line on its own."
os.environ["GLIDE_HOME"] = tempfile.mkdtemp(prefix="glide-test-")

# what the stub planner answers, picked by the request's words, with ids found in the screen list it was sent
CALC_KEYS = [("1", "One"), ("Add", "Plus", "+"), ("2", "Two"), ("Equals", "=")]


def plan_for(request: str, elements: str) -> dict:
    def ref(*labels, role=None):
        for line in elements.splitlines():
            m = re.match(r'(e\d+) (\w+) "(.*?)"', line)
            if m and m.group(3) in labels and (role is None or m.group(2) == role):
                return m.group(1)
        return None

    def first(roles):
        for line in elements.splitlines():
            m = re.match(r"(e\d+) (\w+) ", line)
            if m and m.group(2) in roles:
                return m.group(1)
        return None

    say = lambda actions, text: {"actions": actions, "say": text, "done": True}  # noqa: E731
    if request.startswith("type the test line"):
        target = first(("textarea",)) or first(("textfield",))
        return say([{"do": "type", "id": target, "text": LINE}], "Typed it.") if target else say([], "No text area found.")
    if request.startswith("add one and two"):
        ids = [ref(*names, role="button") for names in CALC_KEYS]
        return say([{"do": "click", "id": i} for i in ids], "That is 3.") if all(ids) else say([], f"Calculator keys not found: {ids}")
    if "send it" in request:
        return say([{"do": "click", "id": ref("Send")}], "Sent.")
    if request.startswith("buy"):
        return say([{"do": "click", "id": ref("Buy now")}], "Bought.")
    return say([], "The stub has no plan for this.")


class Stub(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def reply(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        self.reply(200, {"data": [{"id": "stub"}]}) if self.path == "/v1/models" else self.reply(404, {})

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        user = body["messages"][1]["content"]
        request = user.rsplit("Request: ", 1)[-1]
        elements = user.split("Screen elements:\n", 1)[-1].split("\n\n", 1)[0]
        plan = plan_for(request, elements)
        self.reply(200, {"choices": [{"message": {"content": json.dumps(plan)}}]})


server = ThreadingHTTPServer(("127.0.0.1", 0), Stub)
threading.Thread(target=server.serve_forever, daemon=True).start()
Path(os.environ["GLIDE_HOME"]).mkdir(parents=True, exist_ok=True)
(Path(os.environ["GLIDE_HOME"]) / "config.json").write_text(json.dumps({"localURL": f"http://localhost:{server.server_port}", "brain": "local"}))

import tkinter as tk  # noqa: E402

from glide_win import screen, winput  # noqa: E402  (first: it picks the COM apartment before uiautomation loads comtypes)
from glide_win.config import Config  # noqa: E402
from glide_win.ui import App, SettingsWindow  # noqa: E402

import uiautomation as auto  # noqa: E402
from PIL import ImageGrab  # noqa: E402

failures = []


def check(name, ok, detail=""):
    print(f"{'PASS' if ok else 'FAIL'}  {name}" + (f"  ({detail})" if detail and not ok else ""), flush=True)
    if not ok:
        failures.append(name)
    return ok


def on_ui(fn):
    """Runs fn on the window thread (tkinter may only be touched there) and returns what it returned."""
    got, out = threading.Event(), {}

    def run():
        try:
            out["v"] = fn()
        except Exception as e:
            out["e"] = e
        got.set()
    app.ui.put(run)
    if not got.wait(15):
        raise TimeoutError("the window thread did not answer")
    if "e" in out:
        raise out["e"]
    return out.get("v")


def wait(cond, seconds=10.0):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        try:
            if cond():
                return True
        except Exception:
            pass
        time.sleep(0.2)
    return False


def shot(name, window=None, margin=40, around=None):
    """The whole screen, or the area round one of Glide's windows (and `around`, another window's (left, top, right, bottom))."""
    time.sleep(0.4)
    SHOTS.mkdir(parents=True, exist_ok=True)
    box = None
    if window is not None:
        x, y, w, h = on_ui(lambda: (window.winfo_rootx(), window.winfo_rooty(), window.winfo_width(), window.winfo_height()))
        l, t, r, b = (min(x, around[0]), min(y, around[1]), max(x + w, around[2]), max(y + h, around[3])) if around else (x, y, x + w, y + h)
        sw, sh = on_ui(lambda: (app.root.winfo_screenwidth(), app.root.winfo_screenheight()))
        box = (max(0, l - margin), max(0, t - margin), min(sw, r + margin), min(sh, b + margin))
    ImageGrab.grab(bbox=box, all_screens=True).save(SHOTS / f"{name}.png")


def clear_desktop():
    """Minimises every other app's window (the runner's console above all), so the pictures have the plain desktop behind them."""
    import ctypes
    u = ctypes.windll.user32
    buf = ctypes.create_unicode_buffer(64)
    for h, _, _ in screen.Screen.windows():
        u.GetClassNameW(h, buf, 64)
        if buf.value == "#32770":  # a dialog has no taskbar button, so minimised it would sit on the desktop: hidden instead
            u.ShowWindow(h, 0)
        elif buf.value not in ("Shell_TrayWnd", "Shell_SecondaryTrayWnd", "Progman", "WorkerW"):
            u.ShowWindow(h, 6)  # SW_MINIMIZE


# A stand-in for the mail app the send question is about, in its own process, drawn behind the question box for the picture.
# The click itself is judged on a fixed screen with the same lines, as a hosted runner has no signed-in mail app.
MAIL = """
import tkinter as tk
r = tk.Tk(); r.title("New message - Mail"); r.geometry("620x400+202+150"); r.configure(padx=16, pady=12)
f = ("Segoe UI", 12)
row = tk.Frame(r); row.pack(fill="x"); tk.Label(row, text="To", font=f, width=8, anchor="w").pack(side="left")
e = tk.Entry(row, font=f); e.insert(0, "team@example.com"); e.pack(side="left", fill="x", expand=True)
row = tk.Frame(r); row.pack(fill="x", pady=8); tk.Label(row, text="Subject", font=f, width=8, anchor="w").pack(side="left")
e = tk.Entry(row, font=f); e.insert(0, "Lunch"); e.pack(side="left", fill="x", expand=True)
t = tk.Text(r, font=f, height=9); t.insert("1.0", "Lunch at 1?"); t.pack(fill="both", expand=True)
tk.Button(r, text="Send", font=f, width=10, bg="#2563eb", fg="white").pack(anchor="e", pady=(10, 0))
r.mainloop()
"""


def window_rect(title):
    import ctypes
    from ctypes import wintypes
    h = ctypes.windll.user32.FindWindowW(None, title)
    rc = wintypes.RECT()
    if not h or not ctypes.windll.user32.GetWindowRect(h, ctypes.byref(rc)):
        return None
    return rc.left, rc.top, rc.right, rc.bottom


def request(text, seconds=40.0):
    app.done.clear()
    on_ui(lambda: app.submit(text))
    if not app.done.wait(seconds):
        print(f"--- '{text}' did not finish in {seconds:.0f} s. Where every thread is:", flush=True)
        faulthandler.dump_traceback(file=sys.__stdout__, all_threads=True)
        logs = sorted((Path(os.environ["GLIDE_HOME"]) / "log").glob("*.jsonl"))
        print("--- Glide's log:\n" + (logs[-1].read_text(encoding="utf-8")[-3000:] if logs else "(none)"), flush=True)
        return {"status": "timeout", "say": ""}
    return app.last


def front_on(window_control):
    h = window_control.NativeWindowHandle
    app.agent.screen.fallback = h
    winput.bring_to_front(h)
    return h


def text_of(control):
    for get in (lambda: control.GetValuePattern().Value, lambda: control.GetTextPattern().DocumentRange.GetText(-1)):
        try:
            t = get()
            if t:
                return t
        except Exception:
            pass
    return ""


def fixed_screen():
    class Dummy:
        c = None
    els = {"e1": screen.Element(Dummy(), "textarea", "Message body", False, True, False),
           "e2": screen.Element(Dummy(), "button", "Send", False, True, True),
           "e3": screen.Element(Dummy(), "button", "Buy now", False, True, True)}
    return {"status": "ok", "app": "Mail", "site": "", "window": "New message - Mail", "found": els,
            "elements": 'e1 textarea "Message body" value "Lunch at 1?"\ne2 button "Send"\ne3 button "Buy now"'}


def steps():
    with auto.UIAutomationInitializerInThread():
        time.sleep(1.0)
        check("the shortcut alt+7 was registered", app.loop.hotkey_ok is True)
        check("the tray icon was added", app.loop.tray_ok is True)
        clear_desktop()

        winput.chord("alt+7")
        if check("alt+7 opens the type bar", wait(lambda: on_ui(lambda: app.bar.visible), 5)):
            shot("type-bar", app.bar.w, margin=120)
            winput.type_text("open notepad")
            winput.chord("Return")
            app.done.wait(20)  # the request is still settling once the window shows
        notepad = auto.WindowControl(searchDepth=1, ClassName="Notepad")
        if not check("a request typed in the bar opens Notepad", wait(notepad.Exists, 10)):
            on_ui(app.bar.hide)
            request("open notepad")
        if check("Notepad is open", wait(notepad.Exists, 10)):
            front_on(notepad)
            r = request("type the test line into Notepad")
            doc = notepad.EditControl(searchDepth=6) if notepad.EditControl(searchDepth=6).Exists(1) else notepad.DocumentControl(searchDepth=6)
            got = text_of(doc)
            check("Glide typed the line into Notepad", LINE in got, f"result {r}, Notepad holds {got[:80]!r}, steps {app.history.recent(1)}")
            shot("notepad")

        r = request("open calculator")
        calc = auto.WindowControl(searchDepth=1, Name="Calculator")
        if check("Calculator opens", wait(calc.Exists, 10), f"result {r}"):
            front_on(calc)
            time.sleep(1.0)
            r = request("add one and two on the calculator")
            texts = []
            for c, _ in auto.WalkControl(calc, maxDepth=12):
                if c.ControlTypeName == "TextControl":
                    texts.append(c.Name or "")
            check("Glide clicked 1 + 2 = and the display shows 3", any(t.strip() in ("3", "Display is 3") for t in texts), f"result {r}, texts {texts[:12]}, steps {app.history.recent(1)}")
            shot("calculator")

        clear_desktop()  # Notepad and Calculator would cover the mail window and the settings
        mail = subprocess.Popen([sys.executable, "-c", MAIL])
        wait(lambda: window_rect("New message - Mail"), 10)
        time.sleep(0.5)
        app.agent.fixed = fixed_screen()
        try:
            app.done.clear()
            on_ui(lambda: app.submit("email this to the team and send it"))
            if check("a send step raises the question box", wait(lambda: on_ui(lambda: app.ask_box is not None), 15)):
                shot("question", app.ask_box.w, margin=30, around=window_rect("New message - Mail"))
                on_ui(lambda: app.ask_box.no.invoke())
            app.done.wait(15)
            check("saying no stops the send", (app.last or {}).get("status") == "declined", str(app.last))
            r = request("buy the water bottle")
            check("a buy step is refused with no question", r.get("status") == "denied" and on_ui(lambda: app.ask_box is None), str(r))
        finally:
            app.agent.fixed = None
            mail.kill()

        on_ui(lambda: app.overlay.show("acting", "Typing in Notepad"))
        check("the overlay shows", on_ui(lambda: app.overlay.w.state() != "withdrawn"))
        shot("overlay")
        on_ui(app.overlay.hide)

        def first_run():  # what a new user sees: the default settings, shown but never saved over the test's own
            mine, app.config = app.config, Config()
            try:
                return SettingsWindow(app, first=True)
            finally:
                app.config = mine
        win = on_ui(first_run)
        check("the settings window opens", on_ui(lambda: win.w.winfo_exists() == 1))
        shot("settings", win.w)
        on_ui(win.w.destroy)

        history = Path(os.environ["GLIDE_HOME"]) / "history.jsonl"
        lines = history.read_text(encoding="utf-8").splitlines() if history.exists() else []
        check("each request wrote one activity line", len(lines) >= 5 and all({"asked", "said", "status", "by", "ms", "steps"} <= set(json.loads(x)) for x in lines),
              f"{len(lines)} lines")
        check("no settings file holds a key", "sk-ant" not in (Path(os.environ["GLIDE_HOME"]) / "config.json").read_text())

    for exe in ("notepad.exe", "calc.exe", "CalculatorApp.exe", "win32calc.exe"):
        subprocess.run(["taskkill", "/f", "/im", exe], capture_output=True)
    on_ui(lambda: (app.loop.stop(), app.root.destroy()))


# a hang shows up as where every thread is, once a minute, and the whole test gives up after six minutes
faulthandler.dump_traceback_later(60, repeat=True, file=sys.__stdout__)
watchdog = threading.Timer(360, lambda: (print("--- gave up after six minutes", flush=True), faulthandler.dump_traceback(file=sys.__stdout__), os._exit(1)))
watchdog.daemon = True
watchdog.start()
winput.dpi_aware()
root = tk.Tk()
app = App(root)


def guarded():
    try:
        steps()
    except Exception as e:
        import traceback
        traceback.print_exc()
        check("the live test ran to the end", False, repr(e))
        app.ui.put(root.destroy)


threading.Thread(target=guarded, daemon=True).start()
root.mainloop()
print(f"\n{'all checks passed' if not failures else str(len(failures)) + ' failed: ' + ', '.join(failures)}")
sys.exit(1 if failures else 0)
