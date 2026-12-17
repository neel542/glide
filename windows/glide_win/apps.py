"""The apps on this PC, by the names people use, and how each one is started."""
import os
import re
from pathlib import Path

# Always there on Windows, whatever the Start menu holds. The value is what Windows is asked to start.
BUILT_IN = {
    "Notepad": "notepad.exe", "Calculator": "calc.exe", "File Explorer": "explorer.exe", "Paint": "mspaint.exe",
    "Settings": "ms-settings:", "Task Manager": "taskmgr.exe", "Microsoft Edge": "microsoft-edge:",
    "Command Prompt": "cmd.exe", "Windows PowerShell": "powershell.exe",
}


def _words(s):
    return re.findall(r"[a-z0-9]+", s.lower())


def find(asked: str, installed) -> str:
    """The installed app a name means: "Chrome" is Google Chrome, "the calculator app" is Calculator.
    An exact name wins. Otherwise the shortest app name that has every asked word, or the longest app name found inside what was asked."""
    for name in installed:
        if name.lower() == asked.lower():
            return name
    want = [w for w in _words(asked) if w not in ("the", "my", "app", "application", "browser")]
    if not want:
        return ""
    has = [n for n in installed if all(w in _words(n) for w in want)]
    if has:
        return min(has, key=len)
    inside = [n for n in installed if _words(n) and all(w in want for w in _words(n))]
    return max(inside, key=len) if inside else ""


def installed() -> dict:
    """Name to what starts it: the built-in apps and every shortcut in the Start menu."""
    out = dict(BUILT_IN)
    for base in (os.environ.get("ProgramData"), os.environ.get("APPDATA")):
        if not base:
            continue
        root = Path(base) / "Microsoft" / "Windows" / "Start Menu" / "Programs"
        for lnk in root.rglob("*.lnk") if root.exists() else []:
            name = lnk.stem
            if not re.search(r"uninstall|readme|help|documentation|website", name, re.I):
                out.setdefault(name, str(lnk))
    return out
