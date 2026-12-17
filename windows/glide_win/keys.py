"""Key chords as Windows writes them ("ctrl+shift+t", "win+r", "Return") turned into virtual-key codes."""
import sys

CTRL, SHIFT, ALT, WIN = 0x11, 0x10, 0x12, 0x5B
RETURN, SPACE, DELETE, BACK, ESCAPE = 0x0D, 0x20, 0x2E, 0x08, 0x1B

NAMED = {
    "return": RETURN, "enter": RETURN, "tab": 0x09, "space": SPACE, "backspace": BACK, "delete": DELETE, "del": DELETE,
    "forwarddelete": DELETE, "escape": ESCAPE, "esc": ESCAPE, "home": 0x24, "end": 0x23, "pageup": 0x21, "pagedown": 0x22,
    "left": 0x25, "up": 0x26, "right": 0x27, "down": 0x28, "insert": 0x2D, "printscreen": 0x2C, "apps": 0x5D, "menu": 0x5D,
    **{f"f{n}": 0x6F + n for n in range(1, 13)},
}
MODIFIERS = {"ctrl": CTRL, "control": CTRL, "shift": SHIFT, "alt": ALT, "option": ALT, "win": WIN, "windows": WIN, "super": WIN,
             # a planner taught on a Mac sometimes writes cmd: on Windows that is ctrl
             "cmd": CTRL, "command": CTRL, "meta": CTRL}


def _char(c: str):
    """Where this PC's keyboard layout has a letter or digit. A position is not a letter: on a French keyboard Q is not where A is."""
    if sys.platform == "win32":
        import ctypes
        r = ctypes.windll.user32.VkKeyScanW(ord(c))
        if r != -1 and (r & 0xFF) != 0xFF:
            return r & 0xFF
    if c.isalpha() and c.isascii():
        return ord(c.upper())
    if c.isdigit():
        return ord(c)
    return {"-": 0xBD, "=": 0xBB, ",": 0xBC, ".": 0xBE, "/": 0xBF, ";": 0xBA, "'": 0xDE, "[": 0xDB, "]": 0xDD, "\\": 0xDC, "`": 0xC0}.get(c)


def parse(chord: str):
    """(key code, set of modifier codes), or None for a chord that cannot be pressed. An unknown chord is never pressed."""
    mods, code = set(), None
    for part in [p.strip() for p in (chord or "").lower().split("+")]:
        if part in MODIFIERS:
            mods.add(MODIFIERS[part])
        else:
            c = NAMED.get(part) if len(part) > 1 else _char(part)
            if code is not None or c is None:
                return None
            code = c
    return (code, frozenset(mods)) if code is not None else None


# RegisterHotKey's modifier bits
MOD_BITS = {ALT: 0x1, CTRL: 0x2, SHIFT: 0x4, WIN: 0x8}


def hotkey(chord: str):
    """(modifier bits, key code) for RegisterHotKey. None without ctrl, alt or win: a bare key would be taken from every app's typing."""
    k = parse(chord)
    if not k:
        return None
    code, mods = k
    bits = 0
    for m in mods:
        bits |= MOD_BITS[m]
    if not bits & ~0x4:
        return None
    return bits | 0x4000, code  # 0x4000: MOD_NOREPEAT, holding the keys calls Glide once
