#!/usr/bin/env python3
"""Live check of everything that needs macOS permissions. Nothing here can run until a person has turned on
Accessibility for Glide, so run it right after doing that, with Glide open.

It opens TextEdit, Calculator and a Wikipedia tab, types and clicks in them through Glide, and prints what worked
and how long each step took. Keep your hands off the mouse and keyboard while it runs: Glide stops when you touch them.

    python3 Tests/live.py [path to the Glide binary]
"""
import json, os, re, subprocess, sys, time

BIN = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/Applications/Glide.app/Contents/MacOS/Glide")
fails = 0


def send(**msg):
    out = subprocess.run([BIN, "send", json.dumps(msg)], capture_output=True, text=True, timeout=120).stdout
    try:
        return json.loads(out)
    except ValueError:
        return {"status": "error", "detail": out.strip()}


def check(name, ok, note=""):
    global fails
    fails += not ok
    print(("ok    " if ok else "FAIL  ") + name + (f"  ({note})" if note else ""))
    return ok


def run(*actions):
    r = send(cmd="run", actions=list(actions))
    r["ms"] = sum(x.get("ms", 0) for x in r.get("results", []))
    return r


def find(screen, role, pattern):
    """The id of the first element of that role whose label matches."""
    for line in screen.get("elements", "").splitlines():
        m = re.match(r'(e\d+) (\w+) "(.*?)"', line)
        if m and m.group(2) == role and re.search(pattern, m.group(3), re.I):
            return m.group(1)


def why(r):
    return r.get("detail") or next((x.get("detail") for x in r.get("results", []) if x.get("detail")), r.get("status", ""))


status = send(cmd="status")
if not check("Glide is running", status.get("status") == "ok", why(status)):
    sys.exit("Open Glide first.")
if not check("Accessibility is on for Glide", status.get("trusted") is True):
    sys.exit("Turn on Accessibility for Glide in System Settings, Privacy & Security, then run this again.")

# 1. a native app: read, type, read back
run({"do": "open_app", "name": "TextEdit"}, {"do": "key", "keys": "cmd+n"})
time.sleep(1)
s = send(cmd="screen", app="TextEdit")
check("reads TextEdit", s.get("count", 0) > 0, f'{s.get("count", 0)} elements in {s.get("ms", "?")} ms, {why(s)}')
box = find(s, "textarea", "")
if check("finds the text area", box is not None):
    r = run({"do": "type", "id": box, "text": "Glide live test"})
    check("types into it", r["status"] == "done", f'{r["ms"]} ms, {why(r)}')
    check("the text arrived", "Glide live test" in send(cmd="screen", app="TextEdit").get("elements", ""))
    # a text area has no press action, so this is a real mouse click, which only goes ahead if nothing covers the spot
    r = run({"do": "click", "id": box})
    check("a real mouse click lands", r["status"] == "done", why(r))

# 2. buttons: 7 x 6 on the Calculator
run({"do": "open_app", "name": "Calculator"})
time.sleep(1)
s = send(cmd="screen", app="Calculator")
keys = [find(s, "button", p) for p in (r"^(7|seven)$", r"^(×|multiply)$", r"^(6|six)$", r"^(=|equals?)$")]
if check("finds the Calculator buttons", all(keys), "buttons seen: " + ", ".join(re.findall(r'button "(.*?)"', s.get("elements", "")))[:300]):
    r = run(*[{"do": "click", "id": k} for k in keys])
    check("presses four buttons", r["status"] == "done", f'{r["ms"]} ms for 4 clicks, {why(r)}')
    time.sleep(0.5)
    check("7 x 6 shows 42", "42" in send(cmd="screen", app="Calculator").get("elements", ""))
    run({"do": "click", "id": find(s, "button", r"^(all clear|clear|ac|c)$")})

# 2b. the question before something risky: it must hold the keyboard, so Return answers it and never reaches the app in front
run({"do": "open_app", "name": "TextEdit"})
time.sleep(1)
front = subprocess.run("lsappinfo info -only name $(lsappinfo front)", shell=True, capture_output=True, text=True).stdout
if "TextEdit" not in front:
    print("skip  the risky-step question (TextEdit is not in front, so no key is pressed)")
else:
    import ctypes, threading
    def press_keys():  # real key presses, sent to whatever holds the keyboard: Return after 2 s, Escape after 4 s
        cg = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
        cg.CGEventCreateKeyboardEvent.restype = ctypes.c_void_p
        cg.CGEventCreateKeyboardEvent.argtypes = [ctypes.c_void_p, ctypes.c_uint16, ctypes.c_bool]
        cg.CGEventPost.argtypes = [ctypes.c_uint32, ctypes.c_void_p]
        for key in (36, 53):
            time.sleep(2)
            for down in (True, False):
                cg.CGEventPost(0, cg.CGEventCreateKeyboardEvent(None, key, down))
    before = send(cmd="screen", app="TextEdit").get("elements", "")
    threading.Thread(target=press_keys, daemon=True).start()
    t0 = time.time()
    r = run({"do": "key", "keys": "cmd+delete"})  # a shortcut that can delete, so Glide must ask first
    took = time.time() - t0
    check("asks before a step that can delete, and Escape means no", r["status"] == "declined", f'{r["status"]} after {took:.1f} s')
    check("Return did not answer the question", took > 3, f"{took:.1f} s")
    check("the question held the keyboard", took < 20 and send(cmd="screen", app="TextEdit").get("elements", "") == before,
          "" if took < 20 else "the keys did not reach the question: it gave up on its own after a minute, or this terminal may not send keys")

    # a spoken no answers the question too. A test copy takes what was "said" over its socket: no microphone is opened.
    send(cmd="call")  # the shortcut: a listening session
    threading.Thread(target=lambda: (time.sleep(2), send(cmd="hear", text="No, don't.")), daemon=True).start()
    t0 = time.time()
    r = run({"do": "key", "keys": "cmd+delete"})
    took = time.time() - t0
    check("a spoken no answers the question", r["status"] == "declined" and took < 12, f'{r["status"]} after {took:.1f} s')
    check("and says what did not happen", "Not deleted" in json.dumps(r), json.dumps(r)[:160])
    if send(cmd="status").get("hearing"): send(cmd="call")  # the session ends

# 3. a web page, where browsers only hand over their page when asked
r = run({"do": "open_url", "url": "https://en.wikipedia.org/wiki/Main_Page"})
check("opens a web page", r["status"] == "done", why(r))
time.sleep(3)
s = send(cmd="screen")
if s.get("count", 0) < 15:  # the page tree can still be building on the first read
    time.sleep(2)
    s = send(cmd="screen")
check("reads the page", s.get("count", 0) >= 15, f'{s.get("count", 0)} elements in {s.get("ms", "?")} ms from {s.get("app", "?")}')
check("knows which site it is", s.get("site") == "en.wikipedia.org", s.get("site", ""))
box = find(s, "searchfield", "search") or find(s, "textfield", "search") or find(s, "combobox", "search")
if check("finds the search box", box is not None):
    r = run({"do": "type", "id": box, "text": "skydiving"}, {"do": "key", "keys": "Return"})
    check("types and presses Return in the page", r["status"] == "done", f'{r["ms"]} ms, {why(r)}')
    time.sleep(3)
    s = send(cmd="screen")
    check("the result page loaded", re.search("skydiving|parachuting", s.get("window", "") + s.get("elements", ""), re.I) is not None, s.get("window", ""))

# 4. the whole chain: words in, local planner, actions out
t0 = time.time()
r = send(cmd="ask", text="Open the Calculator app")
check("a spoken-style request works end to end", r.get("status") == "done", f'{time.time() - t0:.1f} s, {why(r)}')

# 5. clicking by sight, only if Screen Recording is on
r = run({"do": "open_url", "url": "https://en.wikipedia.org/wiki/Main_Page"})
time.sleep(3)
send(cmd="screen", app="Google Chrome")  # a click by sight is only made in the app Glide last read (Calculator, just opened, may still be coming forward)
r = run({"do": "click", "target": "the search box at the top of the page"})
if "Screen Recording" in why(r):
    print("skip  clicking by sight (Screen Recording is off, which is fine)")
else:
    check("clicks by sight", r["status"] == "done", f'{r["ms"]} ms, {why(r)}')

print("\nAll of it worked." if not fails else f"\n{fails} step(s) failed. The lines marked FAIL say which.")
sys.exit(1 if fails else 0)
