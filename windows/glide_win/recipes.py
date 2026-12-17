"""A learned route: a trigger with {slots}, and the steps to replay with no model at all."""
import json
import re
import threading
from pathlib import Path
from urllib.parse import quote


def tidy(s: str) -> str:
    return " ".join(s.strip().strip(".!?,").split())


def match(trigger: str, request: str):
    """The slot values if `request` fits `trigger`, ignoring case and end punctuation, else None."""
    # shortcut: the words must match exactly; add fuzzy matching if misses are common
    names = re.findall(r"\{(\w+)\}", trigger)
    pattern = "".join(re.escape(part) if i % 2 == 0 else "(.+?)" for i, part in enumerate(re.split(r"\{\w+\}", tidy(trigger))))
    m = re.fullmatch(pattern, tidy(request), re.I)
    return dict(zip(names, m.groups())) if m else None


def fill(step: dict, slots: dict) -> dict:
    """A step with its slots filled in. Words going into a link are escaped so they cannot change where it points."""
    out = dict(step)
    for k in ("text", "url", "name"):
        if k in out:
            for slot, word in slots.items():
                out[k] = out[k].replace("{" + slot + "}", quote(word, safe="") if k == "url" else word)
    return out


def make(name: str, trigger: str, request: str, trail: list) -> dict:
    if not trail:
        raise ValueError("nothing has been done yet to save")
    slots = match(trigger, request)
    if "{" in trigger and slots is None:
        raise ValueError(f"the trigger must be the user's own words with {{slots}} in place of the parts that change. The user said: {request}")
    steps = []
    for r in trail:
        step = {k: r[k] for k in ("do", "role", "label", "text", "keys", "url", "name") if isinstance(r.get(k), str) and r[k]}
        if step.get("text") == "[withheld]":
            raise ValueError("this task typed something private, so it is not saved as a route")
        for slot, word in (slots or {}).items():
            for k in ("text", "url", "name"):
                if k in step:
                    for form in (word, quote(word, safe=""), word.replace(" ", "+")):
                        step[k] = re.sub(re.escape(form), "{" + slot + "}", step[k], flags=re.I)
        steps.append(step)
    return {"name": name, "trigger": tidy(trigger), "steps": steps, "uses": 0}


class Recipes:
    def __init__(self, file: Path):
        self.file = Path(file)
        self._lock = threading.Lock()
        try:
            self.all = json.loads(self.file.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            self.all = []

    def find(self, request: str):
        for i, r in enumerate(self.all):
            slots = match(r["trigger"], request)
            if slots is not None:
                return i, slots
        return None

    def save(self, recipe: dict):
        with self._lock:
            self.all = [r for r in self.all if r["trigger"].lower() != recipe["trigger"].lower()] + [recipe]
            self.file.write_text(json.dumps(self.all, indent=2, sort_keys=True), encoding="utf-8")
