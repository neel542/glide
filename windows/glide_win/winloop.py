"""One background thread with a Windows message loop: the global shortcut (RegisterHotKey), the watch for the person's own
keys and clicks (low-level hooks, which tell real input from Glide's own) and the tray icon. It talks to the window thread
through a queue of events: "hotkey", "escape2", "tray_bar", "tray_settings", "tray_quit". Windows only."""
import ctypes
import queue
import threading
import time
from ctypes import wintypes

from . import keys

u32 = ctypes.windll.user32
k32 = ctypes.windll.kernel32
LRESULT = ctypes.c_ssize_t
HOOKPROC = ctypes.WINFUNCTYPE(LRESULT, ctypes.c_int, wintypes.WPARAM, wintypes.LPARAM)
WNDPROC = ctypes.WINFUNCTYPE(LRESULT, wintypes.HWND, wintypes.UINT, wintypes.WPARAM, wintypes.LPARAM)

u32.SetWindowsHookExW.restype = ctypes.c_void_p
u32.SetWindowsHookExW.argtypes = [ctypes.c_int, HOOKPROC, wintypes.HINSTANCE, wintypes.DWORD]
u32.CallNextHookEx.restype = LRESULT
u32.CallNextHookEx.argtypes = [ctypes.c_void_p, ctypes.c_int, wintypes.WPARAM, wintypes.LPARAM]
u32.DefWindowProcW.restype = LRESULT
u32.DefWindowProcW.argtypes = [wintypes.HWND, wintypes.UINT, wintypes.WPARAM, wintypes.LPARAM]
u32.CreateWindowExW.restype = wintypes.HWND
u32.LoadIconW.restype = wintypes.HICON
u32.LoadIconW.argtypes = [wintypes.HINSTANCE, ctypes.c_void_p]
u32.CreatePopupMenu.restype = wintypes.HMENU
u32.TrackPopupMenu.argtypes = [wintypes.HMENU, wintypes.UINT, ctypes.c_int, ctypes.c_int, ctypes.c_int, wintypes.HWND, ctypes.c_void_p]
k32.GetModuleHandleW.restype = wintypes.HMODULE
u32.CreateWindowExW.argtypes = [wintypes.DWORD, wintypes.LPCWSTR, wintypes.LPCWSTR, wintypes.DWORD, ctypes.c_int, ctypes.c_int, ctypes.c_int,
                                ctypes.c_int, wintypes.HWND, wintypes.HMENU, wintypes.HINSTANCE, ctypes.c_void_p]
u32.AppendMenuW.argtypes = [wintypes.HMENU, wintypes.UINT, ctypes.c_size_t, wintypes.LPCWSTR]
u32.DestroyMenu.argtypes = [wintypes.HMENU]
u32.PostThreadMessageW.argtypes = [wintypes.DWORD, wintypes.UINT, wintypes.WPARAM, wintypes.LPARAM]
u32.RegisterHotKey.argtypes = [wintypes.HWND, ctypes.c_int, wintypes.UINT, wintypes.UINT]

WM_HOTKEY, WM_QUIT, WM_APP = 0x312, 0x12, 0x8000
TRAY_MSG, RESET_HOTKEY = WM_APP + 1, WM_APP + 2


class KBDLL(ctypes.Structure):
    _fields_ = [("vkCode", wintypes.DWORD), ("scanCode", wintypes.DWORD), ("flags", wintypes.DWORD), ("time", wintypes.DWORD),
                ("dwExtraInfo", ctypes.c_size_t)]


class MSLL(ctypes.Structure):
    _fields_ = [("pt", wintypes.POINT), ("mouseData", wintypes.DWORD), ("flags", wintypes.DWORD), ("time", wintypes.DWORD),
                ("dwExtraInfo", ctypes.c_size_t)]


class WNDCLASSW(ctypes.Structure):
    _fields_ = [("style", wintypes.UINT), ("lpfnWndProc", WNDPROC), ("cbClsExtra", ctypes.c_int), ("cbWndExtra", ctypes.c_int),
                ("hInstance", wintypes.HINSTANCE), ("hIcon", wintypes.HICON), ("hCursor", wintypes.HANDLE), ("hbrBackground", wintypes.HBRUSH),
                ("lpszMenuName", wintypes.LPCWSTR), ("lpszClassName", wintypes.LPCWSTR)]


class NOTIFYICONDATAW(ctypes.Structure):
    _fields_ = [("cbSize", wintypes.DWORD), ("hWnd", wintypes.HWND), ("uID", wintypes.UINT), ("uFlags", wintypes.UINT),
                ("uCallbackMessage", wintypes.UINT), ("hIcon", wintypes.HICON), ("szTip", wintypes.WCHAR * 128), ("dwState", wintypes.DWORD),
                ("dwStateMask", wintypes.DWORD), ("szInfo", wintypes.WCHAR * 256), ("uVersion", wintypes.UINT), ("szInfoTitle", wintypes.WCHAR * 64),
                ("dwInfoFlags", wintypes.DWORD), ("guidItem", ctypes.c_byte * 16), ("hBalloonIcon", wintypes.HICON)]


class Loop:
    def __init__(self, shortcut: str):
        self.events = queue.Queue()
        self.shortcut = shortcut
        self.hotkey_ok = None  # True or False once the shortcut was asked for
        self.tray_ok = None
        self.last_human = 0.0  # monotonic time of the person's last key press, click or scroll
        self._esc = 0.0
        self._tid = 0
        self._ready = threading.Event()
        self._keep = []  # the callbacks Windows holds, kept alive here

    def start(self):
        threading.Thread(target=self._run, name="glide-winloop", daemon=True).start()
        self._ready.wait(5)

    def set_shortcut(self, chord: str):
        self.shortcut, self.hotkey_ok = chord, None
        u32.PostThreadMessageW(self._tid, RESET_HOTKEY, 0, 0)

    def stop(self):
        u32.PostThreadMessageW(self._tid, WM_QUIT, 0, 0)

    def _register(self):
        u32.UnregisterHotKey(None, 1)
        hk = keys.hotkey(self.shortcut)
        self.hotkey_ok = bool(hk) and bool(u32.RegisterHotKey(None, 1, hk[0], hk[1]))

    def _kb(self, n, w, l):
        if n == 0 and w in (0x100, 0x104):  # WM_KEYDOWN, WM_SYSKEYDOWN
            k = ctypes.cast(l, ctypes.POINTER(KBDLL)).contents
            if not k.flags & 0x10:  # LLKHF_INJECTED: Glide's own typing is not the person
                now = time.monotonic()
                self.last_human = now
                if k.vkCode == keys.ESCAPE:
                    if now - self._esc < 0.6:
                        self.events.put("escape2")
                    self._esc = now
        return u32.CallNextHookEx(None, n, w, l)

    def _mouse(self, n, w, l):
        if n == 0 and w in (0x201, 0x204, 0x207, 0x20A, 0x20E):  # button downs and wheels; a mere move is not taking over
            if not ctypes.cast(l, ctypes.POINTER(MSLL)).contents.flags & 0x1:  # LLMHF_INJECTED
                self.last_human = time.monotonic()
        return u32.CallNextHookEx(None, n, w, l)

    def _wndproc(self, h, m, w, l):
        if m == TRAY_MSG and l & 0xFFFF in (0x202, 0x205):  # left or right button up on the icon
            if l & 0xFFFF == 0x202:
                self.events.put("tray_bar")
            else:
                menu = u32.CreatePopupMenu()
                for i, text in ((1, "Type a request"), (2, "Settings"), (3, "Quit Glide")):
                    u32.AppendMenuW(menu, 0, i, text)
                pt = wintypes.POINT()
                u32.GetCursorPos(ctypes.byref(pt))
                u32.SetForegroundWindow(h)
                pick = u32.TrackPopupMenu(menu, 0x100 | 0x80, pt.x, pt.y, 0, h, None)  # TPM_RETURNCMD | TPM_NONOTIFY
                u32.DestroyMenu(menu)
                if pick:
                    self.events.put({1: "tray_bar", 2: "tray_settings", 3: "tray_quit"}[pick])
            return 0
        return u32.DefWindowProcW(h, m, w, l)

    def _tray(self):
        inst = k32.GetModuleHandleW(None)
        proc = WNDPROC(self._wndproc)
        self._keep.append(proc)
        wc = WNDCLASSW(lpfnWndProc=proc, hInstance=inst, lpszClassName="GlideTray")
        u32.RegisterClassW.argtypes = [ctypes.POINTER(WNDCLASSW)]
        u32.RegisterClassW(ctypes.byref(wc))
        hwnd = u32.CreateWindowExW(0, "GlideTray", "Glide", 0, 0, 0, 0, 0, None, None, inst, None)
        nid = NOTIFYICONDATAW(cbSize=ctypes.sizeof(NOTIFYICONDATAW), hWnd=hwnd, uID=1, uFlags=0x1 | 0x2 | 0x4, uCallbackMessage=TRAY_MSG,
                              hIcon=u32.LoadIconW(None, ctypes.c_void_p(32512)), szTip="Glide")
        self.tray_ok = bool(ctypes.windll.shell32.Shell_NotifyIconW(0, ctypes.byref(nid)))  # NIM_ADD
        # shortcut: the icon is not put back if Explorer restarts; listen for TaskbarCreated if people see it vanish
        return nid

    def _run(self):
        self._tid = k32.GetCurrentThreadId()
        for kind, fn in ((13, self._kb), (14, self._mouse)):  # WH_KEYBOARD_LL, WH_MOUSE_LL
            cb = HOOKPROC(fn)
            self._keep.append(cb)
            u32.SetWindowsHookExW(kind, cb, k32.GetModuleHandleW(None), 0)
        self._register()
        nid = self._tray()
        self._ready.set()
        msg = wintypes.MSG()
        while u32.GetMessageW(ctypes.byref(msg), None, 0, 0) > 0:
            if msg.message == WM_HOTKEY:
                self.events.put("hotkey")
            elif msg.message == RESET_HOTKEY:
                self._register()
            u32.TranslateMessage(ctypes.byref(msg))
            u32.DispatchMessageW(ctypes.byref(msg))
        ctypes.windll.shell32.Shell_NotifyIconW(2, ctypes.byref(nid))  # NIM_DELETE
        u32.UnregisterHotKey(None, 1)
