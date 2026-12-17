"""Real mouse and keyboard input (SendInput), the clipboard and window focus, through ctypes. Windows only: import it inside functions."""
import ctypes
import os
import time
from ctypes import wintypes

from . import keys

u32 = ctypes.windll.user32
k32 = ctypes.windll.kernel32

ULONG_PTR = ctypes.c_size_t


class MOUSEINPUT(ctypes.Structure):
    _fields_ = [("dx", wintypes.LONG), ("dy", wintypes.LONG), ("mouseData", wintypes.DWORD), ("dwFlags", wintypes.DWORD),
                ("time", wintypes.DWORD), ("dwExtraInfo", ULONG_PTR)]


class KEYBDINPUT(ctypes.Structure):
    _fields_ = [("wVk", wintypes.WORD), ("wScan", wintypes.WORD), ("dwFlags", wintypes.DWORD), ("time", wintypes.DWORD),
                ("dwExtraInfo", ULONG_PTR)]


class _U(ctypes.Union):
    _fields_ = [("mi", MOUSEINPUT), ("ki", KEYBDINPUT)]


class INPUT(ctypes.Structure):
    _fields_ = [("type", wintypes.DWORD), ("u", _U)]


u32.SendInput.argtypes = [wintypes.UINT, ctypes.POINTER(INPUT), ctypes.c_int]
k32.GlobalAlloc.restype = ctypes.c_void_p
k32.GlobalAlloc.argtypes = [wintypes.UINT, ctypes.c_size_t]
k32.GlobalLock.restype = ctypes.c_void_p
k32.GlobalLock.argtypes = [ctypes.c_void_p]
k32.GlobalUnlock.argtypes = [ctypes.c_void_p]
u32.SetClipboardData.restype = ctypes.c_void_p
u32.SetClipboardData.argtypes = [wintypes.UINT, ctypes.c_void_p]
u32.GetClipboardData.restype = ctypes.c_void_p
u32.WindowFromPoint.argtypes = [wintypes.POINT]
u32.GetAncestor.restype = wintypes.HWND

# keys that need the extended flag, or Windows takes them for the number pad's
EXTENDED = {0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x2D, 0x2E, 0x5B, 0x5D}


def dpi_aware():
    """Coordinates in real pixels, the same ones UI Automation reports, on every monitor."""
    try:
        u32.SetProcessDpiAwarenessContext(ctypes.c_void_p(-4))  # PER_MONITOR_AWARE_V2
    except Exception:
        pass


def _send(items):
    arr = (INPUT * len(items))(*items)
    u32.SendInput(len(items), arr, ctypes.sizeof(INPUT))


def _key(vk, up=False, scan=0, flags=0):
    f = flags | (0x2 if up else 0) | (0x1 if vk in EXTENDED else 0)
    return INPUT(type=1, u=_U(ki=KEYBDINPUT(wVk=vk, wScan=scan or u32.MapVirtualKeyW(vk, 0), dwFlags=f)))


def chord(chord_text: str):
    code, mods = keys.parse(chord_text)
    mods = sorted(mods)
    _send([_key(m) for m in mods] + [_key(code), _key(code, up=True)] + [_key(m, up=True) for m in reversed(mods)])


def type_text(text: str):
    """Types any text as Unicode key events, so the keyboard layout does not change the letters."""
    items = []
    data = text.encode("utf-16-le")
    for i in range(0, len(data), 2):
        c = int.from_bytes(data[i:i + 2], "little")
        items += [INPUT(type=1, u=_U(ki=KEYBDINPUT(wVk=0, wScan=c, dwFlags=0x4))), INPUT(type=1, u=_U(ki=KEYBDINPUT(wVk=0, wScan=c, dwFlags=0x6)))]
    for i in range(0, len(items), 40):
        _send(items[i:i + 40])
        time.sleep(0.005)


def click(x: int, y: int):
    u32.SetCursorPos(int(x), int(y))
    _send([INPUT(type=0, u=_U(mi=MOUSEINPUT(dwFlags=0x2))), INPUT(type=0, u=_U(mi=MOUSEINPUT(dwFlags=0x4)))])


def root_at(x: int, y: int):
    """(top-level window, process id) a real click at this point would land on."""
    h = u32.WindowFromPoint(wintypes.POINT(int(x), int(y)))
    root = u32.GetAncestor(h, 2) if h else 0  # GA_ROOT
    pid = wintypes.DWORD()
    u32.GetWindowThreadProcessId(root, ctypes.byref(pid))
    return root, pid.value


def bring_to_front(hwnd) -> bool:
    if not hwnd or u32.GetForegroundWindow() == hwnd:
        return True
    if u32.IsIconic(hwnd):
        u32.ShowWindow(hwnd, 9)  # SW_RESTORE
    # Windows lets only the app with the last input take the front; a tap of Alt counts as that input
    _send([_key(keys.ALT), _key(keys.ALT, up=True)])
    u32.SetForegroundWindow(hwnd)
    end = time.monotonic() + 0.6
    while time.monotonic() < end and u32.GetForegroundWindow() != hwnd:
        time.sleep(0.02)
    return u32.GetForegroundWindow() == hwnd


def foreground():
    h = u32.GetForegroundWindow()
    pid = wintypes.DWORD()
    u32.GetWindowThreadProcessId(h, ctypes.byref(pid))
    return h, pid.value


def is_own(hwnd) -> bool:
    pid = wintypes.DWORD()
    u32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
    return pid.value == os.getpid()


def _open_clipboard():
    for _ in range(20):
        if u32.OpenClipboard(None):
            return True
        time.sleep(0.02)
    return False


def get_clipboard():
    if not _open_clipboard():
        return None
    try:
        h = u32.GetClipboardData(13)  # CF_UNICODETEXT
        if not h:
            return None
        p = k32.GlobalLock(h)
        try:
            return ctypes.wstring_at(p) if p else None
        finally:
            k32.GlobalUnlock(h)
    finally:
        u32.CloseClipboard()


def _put(fmt, data: bytes):
    h = k32.GlobalAlloc(0x2, len(data))  # GMEM_MOVEABLE
    p = k32.GlobalLock(h)
    ctypes.memmove(p, data, len(data))
    k32.GlobalUnlock(h)
    u32.SetClipboardData(fmt, h)


def set_clipboard(text, passing=False):
    """`passing`: the text is only on its way through, so Windows' clipboard history and cloud clipboard leave it out."""
    if not _open_clipboard():
        raise OSError("the clipboard is in use by another app")
    try:
        u32.EmptyClipboard()
        if text is not None:
            _put(13, (text + "\0").encode("utf-16-le"))
        if passing:
            for name in ("ExcludeClipboardContentFromMonitorProcessing", "CanIncludeInClipboardHistory", "CanUploadToCloudClipboard"):
                _put(u32.RegisterClipboardFormatW(name), (0).to_bytes(4, "little"))
    finally:
        u32.CloseClipboard()
