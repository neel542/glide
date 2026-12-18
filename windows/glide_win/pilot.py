"""One request from start to finish: a saved recipe or an instant route with no model, then the local model, then Claude."""
import json
import re
import time
from urllib.parse import urlencode

from . import apps as applist
from . import guard
from . import recipes as rec
from .brain import PRICES, PlanError


def bare(request: str) -> str:
    """A request without the ways one begins and ends: "Okay, can you just open Notepad please" is "open Notepad"."""
    t = request.strip().strip(".!?,;: ")
    heads = ["hey", "okay", "ok", "so", "now", "and", "then", "also", "first", "please", "can you", "could you", "would you", "will you",
             "i want you to", "i need you to", "i want to", "let's", "go ahead and", "just"]
    peeled = True
    while peeled:
        peeled = False
        for h in heads:
            if t.lower().startswith(h) and len(t) > len(h) and t[len(h)] in " ,":
                t, peeled = t[len(h):].strip().strip(",. "), True
    for tail in (" please", " for me", " now"):
        if t.lower().endswith(tail):
            t = t[: -len(tail)]
    return t


def is_stop(request: str) -> bool:
    t = request.lower().strip().strip(".!?,")
    return re.fullmatch(r"(please )?(no,? )*(stop|cancel|never ?mind|forget it|abort|wait|hold on|hang on)( (that|this|it|the task|this task))?", t) is not None


def to_remember(request: str):
    """The thing to remember, when that is what the words ask; "" for "forget everything you remember"."""
    t = request.strip().strip(".!?,")
    if re.fullmatch(r"forget (everything|all|what) (you remember|i told you|i asked you to remember|you know about me)", t, re.I):
        return ""
    m = re.fullmatch(r"(?:please )?remember (?:that|this:?) (.{3,200})", t, re.I)
    return m.group(1) if m else None


def instant(request: str, apps) -> dict:
    """Requests that need no model at all: "open Notepad", "go to github.com", "google air fryers". None for everything else."""
    t = bare(request)
    low = t.lower()
    if re.fullmatch(r"(go |make (it|this) )?(full ?screen|maximi[sz]e( (this|it|the window|this window))?)", low):
        return {"do": "window", "to": "maximize"}
    if re.fullmatch(r"minimi[sz]e( (this|it|the window|this window))?", low):
        return {"do": "window", "to": "minimize"}
    if re.fullmatch(r"close (this|the) window", low):
        return {"do": "window", "to": "close"}
    m = re.fullmatch(r"scroll (down|up)", low)
    if m:
        return {"do": "key", "keys": "pagedown" if m.group(1) == "down" else "pageup"}
    m = re.fullmatch(r"(?:press|hit) (?:the )?(enter|return|escape|space|tab)(?: key)?", low)
    if m:
        return {"do": "key", "keys": "return" if m.group(1) == "enter" else m.group(1)}
    m = re.fullmatch(r"(?:search youtube for|youtube) (.+)|search (?:for )?(.+) on youtube", t, re.I)
    if m:
        return {"do": "open_url", "url": "https://www.youtube.com/results?" + urlencode({"search_query": m.group(1) or m.group(2)})}
    m = re.fullmatch(r"(?:google|search google for|search the web for) (.+)|search (?:for )?(.+) on google", t, re.I)
    if m:
        return {"do": "open_url", "url": "https://www.google.com/search?" + urlencode({"q": m.group(1) or m.group(2)})}
    m = re.fullmatch(r"(open up|open|launch|start|go to|switch to) (.+)", t, re.I)
    if not m:
        return None
    what = m.group(2)
    if what.lower().startswith("back to "):
        what = what[8:]
    joined = re.sub(r" dot ", ".", what, flags=re.I)
    joined = (joined[4:] if joined.lower().startswith("the ") else joined).replace(" ", "").lower()
    if joined != what and re.fullmatch(r"[a-z0-9-]+(\.[a-z0-9-]+)*\.(com|org|net|in|io|ai|co|app|dev|me|tv|us|uk|gov|edu|info|so|new)", joined):
        what = joined
    if re.fullmatch(r"(https?://)?[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+(/\S*)?", what):
        return {"do": "open_url", "url": what if "://" in what else "https://" + what}
    # only a name that is wholly an installed app's name: "open notes from the meeting" is not an app
    asked = set(re.findall(r"[a-z0-9]+", what.lower())) - {"the", "my", "app", "application", "browser"}
    if m.group(1).lower() == "go to" and asked <= {"calendar", "mail", "maps", "photos", "contacts", "news", "music", "settings"}:
        return None  # "go to calendar" in a browser on Gmail means the website: the model sees what is in front
    app = applist.find(what, apps)
    if not asked or not app or not asked <= set(re.findall(r"[a-z0-9]+", app.lower())):
        return None
    return {"do": "open_app", "name": app}


def describe(a: dict, label=None) -> str:
    k = a.get("do")
    if k == "click":
        return f"click {label or a.get('id', '')}"
    if k == "type":
        return f'type "{a.get("text", "")}"' + (f" in {label}" if label else "")
    return {
        "key": f"press {a.get('keys', '')}", "open_url": f"open {a.get('url', '')}", "open_app": f"open {a.get('name', '')}",
        "paste": f'paste "{a.get("text", "")}"', "window": f"window: {a.get('to', '')}", "close_tab": f"close the tab {label or a.get('id', '')}",
        "note": f"note: {a.get('text', '')}", "point": f"point at {label or a.get('text', '')}", "circle": f"circle {label or 'it'}",
        "wait_for": f"wait for {a.get('what', 'the app')}", "ask_user": "ask you",
    }.get(k, k or "?")


def tidy(actions, is_tab):
    """A planner sometimes closes a tab the long way round: it clicks the tab, then presses ctrl+w. Written as the one step that closes that tab."""
    out, i = [], 0
    while i < len(actions):
        a = actions[i]
        if (a.get("do") == "click" and is_tab(a.get("id", "")) and i + 1 < len(actions) and actions[i + 1].get("do") == "key"
                and actions[i + 1].get("keys", "").lower().replace(" ", "") in ("ctrl+w", "control+w")):
            out.append({"do": "close_tab", "id": a["id"]})
            i += 2
        else:
            out.append(a)
            i += 1
    return out


class Pilot:
    def __init__(self, agent, brain, recipes, log, history=None, memory=None):
        self.agent, self.brain, self.recipes, self.log, self.history = agent, brain, recipes, log, history
        self.memory = memory  # a file, a line per thing the person asked Glide to remember
        if memory and memory.exists():
            brain.remembered = [x for x in memory.read_text(encoding="utf-8").splitlines() if x.strip()]
        self.api_key = lambda: None  # the person's own Claude key; a test copy answers None, so it can never spend their money
        self.on_state = lambda state, text: None  # thinking_local, thinking_claude, acting, asking, idle, stopped
        self.request = ""
        self.trail, self.failed, self.talk = [], [], []
        self.question = None
        self._began, self._via, self._tokens, self._heard = 0.0, "", (0, 0), ""

    @property
    def config(self):
        return self.agent.config

    def cancel(self):
        self.agent.cancelled.set()

    def _finish(self, state, status, text):
        if status == "cancelled":  # stopped or replaced by the person: it ends without a word
            self.agent.cancelled.clear()
            self._record(status, "")
            return {"status": status, "say": ""}
        self.on_state(state, text)
        self._record(status, text)
        return {"status": status, "say": text}

    def _record(self, status, text):
        if not self._began:
            return
        e = {"asked": self._heard, "said": text, "status": status, "by": self._via, "ms": int((time.monotonic() - self._began) * 1000),
             "steps": [describe(s, s.get("label")) for s in self.trail] + self.failed}
        if self._tokens != (0, 0) and self.config.claudeModel in PRICES:
            p = PRICES[self.config.claudeModel]
            e["usd"] = (self._tokens[0] * p[0] + self._tokens[1] * p[1]) / 1_000_000
        if self.history:
            self.history.add(e)
        self.talk = (self.talk + [(self._heard, text, time.monotonic())])[-8:]
        self._began = 0.0

    def _recent(self):
        now = time.monotonic()
        return [line for asked, said, at in self.talk if now - at < 600 for line in (f"User: {asked}", f"You: {said}")]

    def _run(self, actions) -> dict:
        r = self.agent.run(actions)
        for a, res in zip(actions, r["results"]):
            if res["status"] == "ok":
                self.trail.append({**a, **res})
            elif res["status"] == "error":
                shown = dict(a)
                if "text" in a and guard.type_text(a["text"], "textarea", False) != guard.ALLOW:
                    shown["text"] = "[withheld]"
                self.failed.append(f"FAILED: {describe(shown)} ({res.get('detail', 'it did not work')})")
        return r

    @staticmethod
    def _detail(r):
        return (r.get("results") or [{}])[-1].get("detail", "")

    def handle(self, text: str) -> dict:
        self.agent.cancelled.clear()
        self._heard, self._began, self._via, self._tokens = text, time.monotonic(), "This PC", (0, 0)
        if self.question:
            self.request += f"\n(You asked: {self.question} The user answered: {text})"
            self.question = None
        else:
            self.request, self.trail, self.failed = text, [], []
        self.agent.said = self.request

        if self.memory:
            fact = to_remember(self.request)
            if fact is not None:
                self.brain.remembered = [] if not fact else (self.brain.remembered + [fact])[-20:]
                self.memory.write_text("\n".join(self.brain.remembered), encoding="utf-8")
                self._via = "Instant"
                return self._finish("idle", "done", "Forgotten." if not fact else "I will remember that.")

        hit = self.recipes.find(self.request) if "\n" not in self.request else None
        if hit:  # a route that was taught comes first
            i, slots = hit
            self.on_state("acting", self.recipes.all[i]["name"])
            r = self._replay(self.recipes.all[i], slots)
            if r is True:
                self._via = "Recipe"
                return self._finish("idle", "done", "Done.")
            if r:
                return self._finish("stopped", r["status"], self._detail(r))
            # the screen no longer fits the recipe: carry on from here with a model

        quick = instant(self.request, self.agent.apps()) if "\n" not in self.request else None
        if quick:
            self.on_state("acting", "")
            self.agent.read()  # "close this window" means the window in front now
            r = self._run([quick])
            if r["status"] == "done":
                self._via = "Instant"
                what = quick.get("name") or (quick.get("url", "").split("/")[2].replace("www.", "") if quick.get("url") else "")
                return self._finish("idle", "done", f"Opened {what}." if what else "Done.")
            if r["status"] != "error":  # a rule or the person said no
                return self._finish("stopped", r["status"], self._detail(r))
            # it did not work as a shortcut: the model gets the request, and is told what failed

        if self.config.brain == "claude":
            key = self.api_key()
            if not key:
                return self._finish("stopped", "error", "Glide is set to use Claude for everything, and no Claude API key is set. Add one in Settings.")
            return self._work(key)
        return self._work(None)

    def _replay(self, recipe, slots):
        """True when every step ran; the result of the step that stopped it when a rule or the person said no; None to carry on with a model."""
        self.agent.read()
        for raw in recipe["steps"]:
            step = rec.fill(raw, slots)
            if "role" in raw and "label" in raw:
                self.agent.read()
                ids = sorted((k for k, e in self.agent.screen.elements.items() if e.role == raw["role"] and e.label == raw["label"]), key=lambda k: int(k[1:]))
                if not ids:
                    return None
                step["id"] = ids[0]
            step = {k: v for k, v in step.items() if k not in ("role", "label")}
            r = self._run([step])
            if r["status"] in ("denied", "declined", "interrupted", "cancelled"):
                return r
            if r["status"] != "done":
                return None
        return True

    def _screen(self, cloud):
        """What the planner sees. Apps and sites set to look or blocked are never shown to Claude."""
        s = self.agent.read()
        if cloud and s.get("status") == "ok" and self.config.level(self.agent.screen.app, self.agent.screen.host) in ("look", "blocked"):
            self.agent.screen.clear()
            return {"status": "error", "detail": "that app or site is kept on this PC by Glide's settings, so it is not shown to Claude"}
        return s

    def _work(self, key):
        cloud = key is not None
        if cloud:
            self._via = "Claude, on your key"

        def stuck(why, line):
            if not cloud and self.config.brain == "auto" and self.api_key():
                self.log.write({"do": "hand_off", "why": why, "to": "api"})
                return self._work(self.api_key())
            return self._finish("stopped", "error", line if line.endswith(".") else f"I got stuck here: {line}. Say it another way.")

        failures, refusals, empty, before = 0, 0, 0, None
        rounds = 12 if cloud else 20
        for _ in range(rounds):
            if self.agent.cancelled.is_set():
                return self._finish("idle", "cancelled", "")
            self.on_state("thinking_claude" if cloud else "thinking_local", self.request)
            screen = self._screen(cloud)
            try:
                plan = self.brain.plan(self.request, screen, [describe(s, s.get("label")) for s in self.trail] + self.failed,
                                       key=key, talk=[] if cloud else self._recent())
            except PlanError as e:
                self.log.write({"do": "plan_failed", "with": "claude" if cloud else "local", "detail": str(e)})
                return stuck("the local model did not answer", str(e))
            plan.actions = tidy(plan.actions, lambda i: (e := self.agent.screen.elements.get(i)) is not None and e.role == "tab" and not e.in_web)
            self.log.write({"do": "claude_api", "model": self.config.claudeModel, "in": plan.tokens_in, "out": plan.tokens_out, "ms": plan.ms} if cloud
                           else {"do": "plan", "ms": plan.ms, "steps": len(plan.actions), "lines": screen.get("count", 0)})
            self._tokens = (self._tokens[0] + plan.tokens_in, self._tokens[1] + plan.tokens_out)
            if self.agent.cancelled.is_set():  # stopped while the model was thinking: what it came back with is dropped
                return self._finish("idle", "cancelled", "")

            def again(why, line):
                nonlocal failures
                failures += 1
                self.failed.append(f"FAILED: {why}")
                return stuck(why, line) if failures == 2 else None

            off = next((a for a in plan.actions if a.get("do") == "hand_off"), None)
            if off:
                why = off.get("why", "no reason given")
                if cloud:
                    return self._finish("stopped", "error", f"Claude stopped here: {why}")
                if self.config.brain != "local" and self.api_key():
                    return stuck(why, why)
                refusals += 1  # with Claude out of reach the local model carries on itself rather than giving up at the first hard task
                if refusals == 2:
                    return self._finish("stopped", "error", "That needs Claude, and Glide is set to local only." if self.config.brain == "local"
                                        else "This one needs Claude. Add your Claude API key in Glide's settings, then ask again.")
                self.failed.append("FAILED: hand_off (there is nobody to hand this to: do it yourself, one screen at a time)")
                continue
            if not plan.actions and not self.trail and not plan.say.strip():
                empty += 1
                if empty == 2:
                    return self._finish("idle", "done", "I am not sure what to do. Say it once more, with the app or tab by name.")
                self.failed.append("FAILED: you gave no step and no answer. Do what the user asked now, or answer them in one short line.")
                continue
            if not plan.actions:
                return self._finished(plan.say, cloud, answer=True)
            shape = screen.get("elements", "") + json.dumps(plan.actions, sort_keys=True)
            if shape == before:
                end = again("those same steps changed nothing on screen", "Nothing changed when I tried that. Say it another way.")
                if end:
                    return end
                continue
            before = shape
            self.on_state("acting", plan.say)
            r = self._run(plan.actions)
            st = r["status"]
            if st == "done":
                if plan.done:
                    return self._finished(plan.say, cloud)
            elif st == "cancelled":
                return self._finish("idle", "cancelled", "")
            elif st == "ask_user":
                self.question = self._detail(r)
                return self._finish("asking", "ask_user", self.question)
            elif st == "error":
                failures += 1
                if failures == 2:
                    return stuck(f"the plan failed twice: {self._detail(r)}", self._detail(r))
            else:  # a rule or the person said no, or the person took over: never work around it
                return self._finish("stopped", st, self._detail(r))
        return stuck(f"the task did not finish in {rounds} rounds",
                     "That was more steps than I take in one go, so I stopped part way. Tell me the next step and I will carry on.")

    def _finished(self, line, cloud, answer=False):
        # a task Claude was paid to work out is kept, so the same request replays next time with no model at all;
        # an answer is not: asked again, a question wants the answer, not the steps that found it
        if cloud and not answer and "\n" not in self.request:
            try:
                self.recipes.save(rec.make(self.request[:48], self.request, self.request, self.trail))
            except ValueError:
                pass
        return self._finish("idle", "done", line)
