"""The parts of Glide with real logic, tested without Windows: `python windows/tests/test_core.py`."""
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from glide_win import brain, guard, keys, mcp, pilot, recipes, screen  # noqa: E402
from glide_win.act import Agent, Ask  # noqa: E402
from glide_win.config import Config  # noqa: E402
from glide_win.log import History, Log  # noqa: E402


class Node:
    """A fake UI tree node, shaped as screen.build expects."""

    def __init__(self, role="", name="", value="", secure=False, offscreen=False, selected=False, kids=()):
        self.role, self.name, self.value, self.secure, self.offscreen, self.selected = role, name, value, secure, offscreen, selected
        self.key = (id(self),)
        self.kids = list(kids)

    def children(self):
        return self.kids


def judge(a, element=None, app="Notepad", host=None, focused=None, config=None, request=""):
    return guard.judge(a, element, focused, app, host, config or Config(), request)[0]


class PlanParsing(unittest.TestCase):
    def test_reads_a_plan(self):
        actions, say, done = brain.parse('{"actions":[{"do":"click","id":"e3"}],"say":"Done.","done":true}')
        self.assertEqual(actions, [{"do": "click", "id": "e3"}])
        self.assertEqual((say, done), ("Done.", True))

    def test_done_defaults_to_true_and_ignore_is_dropped(self):
        actions, _, done = brain.parse('{"actions":[{"do":"ignore"},{"do":"key","keys":"ctrl+s"}]}')
        self.assertEqual(actions, [{"do": "key", "keys": "ctrl+s"}])
        self.assertTrue(done)
        self.assertFalse(brain.parse('{"actions":[],"done":false}')[2])

    def test_unreadable_plans_raise(self):
        for bad in ("not json", '{"say":"hi"}', '{"actions":"click e1"}', '{"actions":["click"]}'):
            with self.assertRaises(brain.PlanError):
                brain.parse(bad)

    def test_shape_allows_only_known_steps(self):
        shape = brain.plan_shape(8)
        kinds = [s["properties"]["do"]["enum"][0] for s in shape["properties"]["actions"]["items"]["anyOf"]]
        self.assertIn("type", kinds)
        self.assertNotIn("ignore", kinds)
        self.assertEqual(shape["properties"]["actions"]["maxItems"], 8)
        typed = next(s for s in shape["properties"]["actions"]["items"]["anyOf"] if s["properties"]["do"]["enum"] == ["type"])
        self.assertEqual(typed["required"], ["do", "id", "text"])

    def test_hints_sit_next_to_the_request(self):
        b = brain.Brain(Config(plannerModel="m"))
        m = b.message("write hello to the team", {"app": "Notepad", "elements": 'e1 textarea "Text editor"'}, [], False, [])
        self.assertTrue(m.endswith("Request: write hello to the team"))
        self.assertIn("Typing is not sending", m)
        self.assertNotIn("Typing is not sending", b.system())
        self.assertIn("Tips for Notepad", m)

    def test_local_plan_through_a_stub_server(self):
        b = brain.Brain(Config())
        sent = []

        def send(url, body, timeout):
            sent.append(url)
            if url.endswith("/api/v0/models"):
                return {"data": [{"id": "embed-x", "type": "embeddings", "state": "loaded"}, {"id": "small", "type": "llm", "state": "not-loaded"},
                                 {"id": "big", "type": "llm", "state": "loaded"}]}
            self.assertEqual(body["model"], "big")
            self.assertEqual(body["response_format"]["type"], "json_schema")
            return {"choices": [{"message": {"content": '{"actions":[{"do":"key","keys":"ctrl+s"}],"say":"Saved.","done":true}'}}]}
        b.send = send
        p = b.plan("save it", {"app": "Notepad", "elements": ""})
        self.assertEqual(p.actions, [{"do": "key", "keys": "ctrl+s"}])
        self.assertEqual(sent[0], "http://localhost:1234/api/v0/models")

    def test_screen_never_goes_to_a_remote_planner_address(self):
        b = brain.Brain(Config(localURL="http://203.0.113.5:1234", plannerModel="m"))
        b.send = lambda *a: self.fail("nothing may be sent")
        with self.assertRaises(brain.PlanError):
            b.plan("hi", {"app": "Notepad", "elements": ""})


class Safety(unittest.TestCase):
    def test_sending_deleting_posting_ask_first(self):
        for label in ("Send", "Delete", "Post", "Publish", "Submit", "Empty Recycle Bin"):
            self.assertEqual(judge({"do": "click", "id": "e1"}, ("button", label, False)), "confirm", label)
        self.assertEqual(judge({"do": "click", "id": "e1"}, ("button", "Save", False)), "allow")

    def test_space_on_a_focused_send_button_is_the_click(self):
        c = Config()
        self.assertEqual(guard.judge({"do": "key", "keys": "space"}, ("button", "Send", False), "button", "Chrome", "mail.google.com", c)[0], "confirm")
        self.assertEqual(guard.judge({"do": "key", "keys": "space"}, ("button", "Next", False), "button", "Chrome", "mail.google.com", c)[0], "allow")

    def test_buying_is_refused_even_with_every_switch_off(self):
        off = Config(askBeforeCommit=False, askBeforeSecrets=False, blockPasswordFields=False, appLimits=False)
        for label in ("Buy Now", "Pay 499", "Place your order", "Purchase", "Complete payment"):
            self.assertEqual(judge({"do": "click", "id": "e1"}, ("button", label, False), config=off), "deny", label)
        self.assertEqual(judge({"do": "key", "keys": "Return"}, ("button", "Buy Now", False), config=off), "deny")
        # plain words a shop draws as its button, and a lead-in before the order, are refused the same way
        for label in ("Confirm and pay", "Make a payment", "Proceed to pay"):
            self.assertEqual(judge({"do": "click", "id": "e1"}, ("button", label, False), config=off), "deny", label)
        self.assertEqual(judge({"do": "click", "id": "e1"}, ("statictext", "Buy Now", False), config=off), "deny")
        self.assertEqual(judge({"do": "click", "id": "e1"}, ("button", "Continue to payment", False), config=off), "allow")
        self.assertEqual(judge({"do": "click", "id": "e1"}, ("button", "Add to Cart", False)), "allow")
        self.assertEqual(judge({"do": "click", "id": "e1"}, ("tab", "Buy now - Shop", False)), "allow")

    def test_human_checks_are_never_clicked(self):
        off = Config(askBeforeCommit=False, appLimits=False)
        for label in ("I'm not a robot", "Verify you are human", "captcha"):
            self.assertEqual(judge({"do": "click", "id": "e1"}, ("checkbox", label, False), config=off), "deny", label)

    def test_password_fields(self):
        self.assertEqual(judge({"do": "type", "id": "e1", "text": "x"}, ("textfield", "Password", True)), "deny")
        self.assertEqual(judge({"do": "type", "id": "e1", "text": "x"}, ("textfield", "Password", True), config=Config(blockPasswordFields=False)), "allow")

    def test_codes_and_passwords_in_messages(self):
        self.assertEqual(judge({"do": "type", "id": "e1", "text": "my code is 482913"}, ("textarea", "Message", False)), "confirm")
        self.assertEqual(judge({"do": "paste", "text": "the password is tulip"}, None), "confirm")
        self.assertEqual(judge({"do": "type", "id": "e1", "text": "482913"}, ("textarea", "Message", False), config=Config(askBeforeSecrets=False)), "allow")
        self.assertEqual(judge({"do": "type", "id": "e1", "text": "see you at 5"}, ("textarea", "Message", False)), "allow")

    def test_return_in_a_message_box_and_explorer_delete(self):
        self.assertEqual(judge({"do": "key", "keys": "Return"}, None, focused="textarea"), "confirm")
        self.assertEqual(judge({"do": "key", "keys": "ctrl+Return"}, None), "confirm")
        self.assertEqual(judge({"do": "key", "keys": "Return"}, None, focused="searchfield"), "allow")
        self.assertEqual(judge({"do": "key", "keys": "Delete"}, None, app="File Explorer"), "confirm")
        self.assertEqual(judge({"do": "key", "keys": "shift+delete"}, None), "confirm")
        self.assertEqual(judge({"do": "key", "keys": "Return"}, None, app="Slack", focused="textfield"), "confirm")

    def test_settings_protections_and_blocked_apps(self):
        self.assertEqual(judge({"do": "click", "id": "e1"}, ("checkbox", "Microsoft Defender Firewall", False), app="Settings"), "confirm")
        self.assertEqual(judge({"do": "click", "id": "e1"}, ("checkbox", "Bluetooth", False), app="Settings"), "allow")
        self.assertEqual(judge({"do": "open_app", "name": "Windows PowerShell"}, None), "deny")
        self.assertEqual(judge({"do": "click", "id": "e1"}, ("button", "Log in", False), app="Microsoft Edge", host="www.paypal.com"), "deny")

    def test_links(self):
        self.assertEqual(judge({"do": "open_url", "url": "file:///C:/x.exe"}, None), "deny")
        self.assertEqual(judge({"do": "open_url", "url": "https://files.example.net/a"}, None), "allow")
        self.assertEqual(judge({"do": "open_url", "url": "https://files.example.net/a"}, None, config=Config(askBeforeLinks=True)), "confirm")
        self.assertEqual(judge({"do": "open_url", "url": "https://github.com/x"}, None, config=Config(askBeforeLinks=True)), "allow")

    def test_the_order_itself_is_the_yes(self):
        self.assertTrue(guard.orders("Send it.", "send"))
        self.assertTrue(guard.orders("ok send the email now", "send"))
        self.assertFalse(guard.orders("write to Asha and send it", "send"))
        self.assertEqual(Ask('Click "Send"', "This looks like it sends, deletes, pays or posts, and may not be undoable.", "Outlook").always, "send@outlook")


class Keys(unittest.TestCase):
    def test_chords(self):
        self.assertEqual(keys.parse("ctrl+shift+t"), (ord("T"), frozenset({keys.CTRL, keys.SHIFT})))
        self.assertEqual(keys.parse("cmd+l"), (ord("L"), frozenset({keys.CTRL})))
        self.assertEqual(keys.parse("Return")[0], keys.RETURN)
        self.assertIsNone(keys.parse("ctrl+banana"))
        self.assertIsNone(keys.parse("a+b"))

    def test_hotkey(self):
        self.assertEqual(keys.hotkey("alt+7"), (0x1 | 0x4000, ord("7")))
        self.assertIsNone(keys.hotkey("7"))
        self.assertIsNone(keys.hotkey("shift+7"))


class ScreenList(unittest.TestCase):
    def tree(self):
        page = Node("webarea", "Inbox", value="https://mail.example.com/inbox", kids=[
            Node("heading", "Inbox"),
            Node("link", "Compose", kids=[Node("statictext", "Compose")]),
            Node("textfield", "Password", value="hunter2", secure=True),
            Node("textarea", 'Say "hi"\nthere', value="line one\nline two"),
            Node("button", "Below the fold", offscreen=True),
            Node("statictext", "...")])
        return Node("", "Window", kids=[Node("tab", "Inbox", selected=True), Node("tab", "News"), page])

    def test_lines(self):
        lines, found, site, _ = screen.build(self.tree(), browser=True)
        self.assertEqual(lines[:4], ['e1 tab "Inbox" value "in front"', 'e2 tab "News"', 'e3 heading "Inbox"', 'e4 link "Compose"'])
        self.assertEqual(lines[4], 'e5 textfield "Password" secure')
        self.assertEqual(lines[5], "e6 textarea \"Say 'hi' there\" value \"line one line two\"")
        self.assertEqual(lines[-1], "(not everything is listed: pagedown or pageup brings up more of the page)")
        self.assertEqual(site, "mail.example.com")
        self.assertTrue(found["e4"].in_web and found["e4"].pressable)
        self.assertFalse(found["e1"].in_web)
        self.assertNotIn("hunter2", "\n".join(lines))

    def test_limit_and_clip(self):
        root = Node("", "W", kids=[Node("button", "x" * 200)] + [Node("button", f"b{i}") for i in range(10)])
        lines, *_ = screen.build(root, limit=3)
        self.assertEqual(len(lines), 4)
        self.assertEqual(lines[0], 'e1 button "' + "x" * 80 + '"')


class Settings(unittest.TestCase):
    def test_defaults_and_bad_values(self):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / "config.json"
            c = Config.load(path)
            self.assertTrue(c.askBeforeCommit and c.askBeforeSecrets and c.blockPasswordFields and c.stopOnTouch and c.escapeTwice)
            self.assertEqual((c.shortcut, c.localURL, c.plannerModel, c.claudeModel), ("alt+7", "http://localhost:1234", "", "claude-opus-5-5"))
            path.write_text(json.dumps({"stopOnTouch": False, "shortcut": 7, "unknown": 1, "brain": "local"}))
            c = Config.load(path)
            self.assertFalse(c.stopOnTouch)
            self.assertEqual((c.shortcut, c.brain), ("alt+7", "local"))
            c.save(path)
            self.assertNotIn("key", json.loads(path.read_text()).get("claudeModel", "").lower() + "".join(json.loads(path.read_text())))

    def test_levels(self):
        c = Config()
        self.assertEqual(c.level("Command Prompt", None), "blocked")
        self.assertEqual(c.level("Git Bash", None), "blocked")
        self.assertEqual(c.level("Microsoft Edge", "www.paypal.com"), "look")
        self.assertEqual(c.level("Notepad", None), "normal")
        self.assertEqual(Config(appLimits=False).level("Command Prompt", None), "normal")


class InstantRoutes(unittest.TestCase):
    APPS = {"Notepad": "notepad.exe", "Calculator": "calc.exe", "Google Chrome": "x.lnk", "Microsoft Edge": "microsoft-edge:", "File Explorer": "explorer.exe"}

    def test_routes(self):
        i = lambda t: pilot.instant(t, self.APPS)  # noqa: E731
        self.assertEqual(i("Open Notepad"), {"do": "open_app", "name": "Notepad"})
        self.assertEqual(i("okay can you just open chrome please"), {"do": "open_app", "name": "Google Chrome"})
        self.assertEqual(i("go to github.com"), {"do": "open_url", "url": "https://github.com"})
        self.assertEqual(i("open youtube dot com"), {"do": "open_url", "url": "https://youtube.com"})
        self.assertEqual(i("google air fryers")["url"], "https://www.google.com/search?q=air+fryers")
        self.assertEqual(i("search youtube for lofi beats")["url"], "https://www.youtube.com/results?search_query=lofi+beats")
        self.assertEqual(i("maximize this window"), {"do": "window", "to": "maximize"})
        self.assertEqual(i("scroll down"), {"do": "key", "keys": "pagedown"})
        self.assertEqual(i("press enter"), {"do": "key", "keys": "return"})
        self.assertIsNone(i("open the notes from the meeting"))
        self.assertIsNone(i("write a poem"))
        self.assertIsNone(i("go to calendar"))

    def test_stop_and_remember(self):
        self.assertTrue(pilot.is_stop("stop"))
        self.assertTrue(pilot.is_stop("No, cancel that."))
        self.assertFalse(pilot.is_stop("stop the music"))
        self.assertEqual(pilot.to_remember("remember that my sister is Asha"), "my sister is Asha")
        self.assertEqual(pilot.to_remember("forget everything you remember"), "")
        self.assertIsNone(pilot.to_remember("open notepad"))

    def test_click_then_ctrl_w_becomes_close_tab(self):
        out = pilot.tidy([{"do": "click", "id": "e2"}, {"do": "key", "keys": "ctrl+w"}, {"do": "click", "id": "e5"}], lambda i: i == "e2")
        self.assertEqual(out, [{"do": "close_tab", "id": "e2"}, {"do": "click", "id": "e5"}])


class FakeNode:
    def __init__(self):
        self.c = None


def fixed_screen():
    els = {"e1": screen.Element(FakeNode(), "textarea", "Message body", False, False, False),
           "e2": screen.Element(FakeNode(), "button", "Send", False, False, True),
           "e3": screen.Element(FakeNode(), "button", "Buy now", False, True, True)}
    return {"status": "ok", "app": "Outlook", "site": "", "window": "New message", "found": els,
            "elements": 'e1 textarea "Message body"\ne2 button "Send"\ne3 button "Buy now"'}


class AgentGates(unittest.TestCase):
    """The real step runner on a made-up screen: the gates stop before anything touches Windows."""

    def agent(self, answer):
        self.d = tempfile.TemporaryDirectory()
        self.asked = []
        a = Agent(Config(), Log(Path(self.d.name) / "log"), lambda ask: self.asked.append(ask) or answer)
        a.fixed = fixed_screen()
        a.read()
        return a

    def tearDown(self):
        self.d.cleanup()

    def test_send_asks_and_no_stops(self):
        a = self.agent(False)
        r = a.run([{"do": "click", "id": "e2"}])
        self.assertEqual(r["status"], "declined")
        self.assertEqual(self.asked[0].what, 'Click "Send"')
        self.assertEqual(self.asked[0].verb, "send")

    def test_buy_is_refused_without_a_question(self):
        a = self.agent(True)
        r = a.run([{"do": "click", "id": "e3"}])
        self.assertEqual(r["status"], "denied")
        self.assertEqual(self.asked, [])

    def test_unknown_id_and_ask_user(self):
        a = self.agent(True)
        self.assertEqual(a.run([{"do": "click", "id": "e9"}])["status"], "error")
        self.assertEqual(a.run([{"do": "ask_user", "question": "Which one?"}])["status"], "ask_user")

    def test_a_new_read_keeps_its_ids_after_an_app_was_opened(self):
        a = self.agent(True)
        a._moved = True  # the last request opened an app
        a.read()
        self.assertEqual(a.run([{"do": "click", "id": "e3"}])["status"], "denied")  # e3 still means "Buy now"

    def test_touching_the_mouse_stops(self):
        import time
        a = self.agent(True)
        a.last_human = lambda: time.monotonic() + 1
        self.assertEqual(a.run([{"do": "note", "text": "x"}])["status"], "interrupted")


class FakeAgent:
    """Stands in for the step runner in the request tests."""

    def __init__(self, config):
        import threading
        self.config = config
        self.cancelled = threading.Event()
        self.screen = type("S", (), {"app": "Notepad", "host": "", "elements": {}, "clear": lambda s: None})()
        self.ran, self.said = [], ""

    def apps(self):
        return {"Notepad": "notepad.exe"}

    def read(self, app=None):
        return {"status": "ok", "app": "Notepad", "site": "", "elements": 'e1 textarea "Text editor"', "count": 1}

    def run(self, actions):
        self.ran += actions
        results = []
        for a in actions:
            if a["do"] == "ask_user":
                return {"status": "ask_user", "results": results + [{"do": "ask_user", "status": "ask_user", "detail": a["question"]}]}
            results.append({"do": a["do"], "status": "ok", "ms": 1})
        return {"status": "done", "results": results}


class Requests(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.TemporaryDirectory()
        folder = Path(self.d.name)
        self.config = Config(plannerModel="m")
        self.agent = FakeAgent(self.config)
        self.brain = brain.Brain(self.config)
        self.history = History(folder / "history.jsonl")
        self.p = pilot.Pilot(self.agent, self.brain, recipes.Recipes(folder / "recipes.json"), Log(folder / "log"), self.history, folder / "memory.txt")

    def tearDown(self):
        self.d.cleanup()

    def reply(self, *plans):
        plans = list(plans)
        self.brain.send = lambda url, body, timeout: {"choices": [{"message": {"content": json.dumps(plans.pop(0))}}]}

    def test_instant_needs_no_model(self):
        self.brain.send = lambda *a: self.fail("no model for an instant route")
        r = self.p.handle("open notepad")
        self.assertEqual((r["status"], r["say"]), ("done", "Opened Notepad."))
        self.assertEqual(self.history.recent()[-1]["by"], "Instant")

    def test_model_plan_runs_and_is_recorded(self):
        self.reply({"actions": [{"do": "type", "id": "e1", "text": "hello"}], "say": "Typed.", "done": True})
        r = self.p.handle("write hello")
        self.assertEqual(r["say"], "Typed.")
        self.assertEqual(self.agent.ran, [{"do": "type", "id": "e1", "text": "hello"}])
        e = self.history.recent()[-1]
        self.assertEqual({k: e[k] for k in ("asked", "said", "status", "by")}, {"asked": "write hello", "said": "Typed.", "status": "done", "by": "This PC"})

    def test_hand_off_without_a_key_says_so(self):
        self.p.api_key = lambda: None
        off = {"actions": [{"do": "hand_off", "why": "too hard"}], "say": "", "done": True}
        self.reply(off, off)
        r = self.p.handle("do my taxes")
        self.assertEqual(r["status"], "error")
        self.assertIn("Claude API key", r["say"])

    def test_answer_then_question_and_reply(self):
        self.reply({"actions": [{"do": "ask_user", "question": "Which file?"}], "say": "", "done": False},
                   {"actions": [], "say": "Opened it.", "done": True})
        self.assertEqual(self.p.handle("open my notes file")["say"], "Which file?")
        self.assertEqual(self.p.handle("the shopping one")["say"], "Opened it.")
        self.assertIn("The user answered: the shopping one", self.p.request)

    def test_remember(self):
        self.assertEqual(self.p.handle("remember that I like short answers")["say"], "I will remember that.")
        self.assertEqual(self.brain.remembered, ["I like short answers"])


class Recipes(unittest.TestCase):
    def test_make_and_fill(self):
        r = recipes.make("yt", "search youtube for {q}", "search youtube for lofi beats",
                         [{"do": "open_url", "url": "https://www.youtube.com/results?search_query=lofi+beats"}])
        self.assertEqual(r["steps"][0]["url"], "https://www.youtube.com/results?search_query={q}")
        self.assertEqual(recipes.fill(r["steps"][0], {"q": "a&b"})["url"], "https://www.youtube.com/results?search_query=a%26b")
        with self.assertRaises(ValueError):
            recipes.make("x", "x", "x", [{"do": "type", "text": "[withheld]"}])


class MCP(unittest.TestCase):
    def test_protocol(self):
        with tempfile.TemporaryDirectory() as d:
            a = Agent(Config(), Log(Path(d) / "log"), lambda ask: False)
            a.fixed = fixed_screen()
            s = mcp.Server(a, recipes.Recipes(Path(d) / "r.json"), Log(Path(d) / "log"))
            init = s.handle({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}})
            self.assertEqual(init["result"]["protocolVersion"], "2025-06-18")
            names = [t["name"] for t in s.handle({"jsonrpc": "2.0", "id": 2, "method": "tools/list"})["result"]["tools"]]
            self.assertEqual(names, ["get_screen", "execute_plan", "save_recipe", "say"])
            got = s.handle({"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "get_screen", "arguments": {}}})
            self.assertIn('e2 button "Send"', got["result"]["content"][0]["text"])
            got = s.handle({"jsonrpc": "2.0", "id": 4, "method": "tools/call",
                            "params": {"name": "execute_plan", "arguments": {"request": "send it", "actions": [{"do": "click", "id": "e3"}]}}})
            self.assertTrue(got["result"]["content"][0]["text"].startswith("denied at step 1"))
            # "send it" written by the AI app (or put there by a page it read) is not the person's yes: Send is still asked about
            got = s.handle({"jsonrpc": "2.0", "id": 6, "method": "tools/call",
                            "params": {"name": "execute_plan", "arguments": {"request": "send it", "actions": [{"do": "click", "id": "e2"}]}}})
            self.assertTrue(got["result"]["content"][0]["text"].startswith("declined at step 1"), got["result"]["content"][0]["text"])
            self.assertIsNone(s.handle({"jsonrpc": "2.0", "method": "notifications/initialized"}))
            self.assertEqual(s.handle({"jsonrpc": "2.0", "id": 5, "method": "nope"})["error"]["code"], -32601)


class PointCheck(unittest.TestCase):
    """What is really under a click is judged as that click: a Buy button there is refused, plain words there are aimed at again."""

    def check(self, name, control_type):
        import types
        from unittest import mock
        import glide_win
        with tempfile.TemporaryDirectory() as d:
            a = Agent(Config(askBeforeCommit=False), Log(Path(d) / "log"), lambda ask: True)
            a.screen.pid = 7
            winput = types.SimpleNamespace(root_at=lambda x, y: (None, 7))
            auto = types.SimpleNamespace(ControlFromPoint=lambda x, y: types.SimpleNamespace(Name=name, ControlTypeName=control_type))
            with mock.patch.dict(sys.modules, {"glide_win.winput": winput, "uiautomation": auto}), \
                    mock.patch.object(glide_win, "winput", winput, create=True):
                a._check_point(1, 2, "Mummy")

    def test_a_buy_button_under_the_click_is_refused(self):
        from glide_win.act import Stop
        with self.assertRaises(Stop):
            self.check("Buy now", "ButtonControl")

    def test_plain_words_under_the_click_are_aimed_at_again(self):
        with self.assertRaises(screen.Fail):
            self.check("Pay me back tomorrow", "TextControl")
        self.check("Mummy", "TextControl")  # the thing meant: nothing to judge again


class ComApartment(unittest.TestCase):
    def test_every_thread_joins_the_multithreaded_apartment(self):
        self.assertEqual(sys.coinit_flags, 0)  # set by importing glide_win, before comtypes reads it


class NoSecretsInFiles(unittest.TestCase):
    def test_no_key_field_in_settings(self):
        self.assertFalse(any("key" in f.lower() and f != "alwaysAllow" for f in Config.__dataclass_fields__))


if __name__ == "__main__":
    unittest.main(verbosity=1)
