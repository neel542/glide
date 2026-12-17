"""The Claude API key, kept in the Windows Credential Manager: never in the settings file, the log or a reply."""
import ctypes
import sys

TARGET = "Glide/anthropic-api-key"


class CREDENTIAL(ctypes.Structure):
    _fields_ = [("Flags", ctypes.c_uint32), ("Type", ctypes.c_uint32), ("TargetName", ctypes.c_wchar_p), ("Comment", ctypes.c_wchar_p),
                ("LastWritten", ctypes.c_uint64), ("CredentialBlobSize", ctypes.c_uint32), ("CredentialBlob", ctypes.POINTER(ctypes.c_char)),
                ("Persist", ctypes.c_uint32), ("AttributeCount", ctypes.c_uint32), ("Attributes", ctypes.c_void_p),
                ("TargetAlias", ctypes.c_wchar_p), ("UserName", ctypes.c_wchar_p)]


def _api():
    a = ctypes.windll.advapi32
    a.CredReadW.argtypes = [ctypes.c_wchar_p, ctypes.c_uint32, ctypes.c_uint32, ctypes.POINTER(ctypes.POINTER(CREDENTIAL))]
    a.CredWriteW.argtypes = [ctypes.POINTER(CREDENTIAL), ctypes.c_uint32]
    a.CredDeleteW.argtypes = [ctypes.c_wchar_p, ctypes.c_uint32, ctypes.c_uint32]
    a.CredFree.argtypes = [ctypes.c_void_p]
    return a


def read(target=TARGET):
    if sys.platform != "win32":
        return None
    a, p = _api(), ctypes.POINTER(CREDENTIAL)()
    if not a.CredReadW(target, 1, 0, ctypes.byref(p)):  # 1: CRED_TYPE_GENERIC
        return None
    try:
        c = p.contents
        return ctypes.string_at(c.CredentialBlob, c.CredentialBlobSize).decode("utf-8") or None
    finally:
        a.CredFree(p)


def save(key, target=TARGET) -> bool:
    """Saves the key, or removes it when `key` is empty. False when Windows refused, and then the old key is still there."""
    if sys.platform != "win32":
        return False
    a = _api()
    if not key:
        return bool(a.CredDeleteW(target, 1, 0)) or read(target) is None
    blob = key.encode("utf-8")
    buf = ctypes.create_string_buffer(blob, len(blob))
    c = CREDENTIAL(Type=1, TargetName=target, CredentialBlobSize=len(blob), CredentialBlob=ctypes.cast(buf, ctypes.POINTER(ctypes.c_char)),
                   Persist=2, UserName="anthropic-api-key")  # 2: CRED_PERSIST_LOCAL_MACHINE, kept for this Windows user on this PC
    return bool(a.CredWriteW(ctypes.byref(c), 0))
