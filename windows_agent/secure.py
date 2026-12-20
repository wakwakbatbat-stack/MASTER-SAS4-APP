"""تشفير البيانات الحساسة على الجهاز بتشفير ويندوز نفسه (DPAPI): بيتفك على نفس الجهاز ونفس اليوزر بس.
الـ CVV وباسورد WE ومفتاح Claude ومفتاح الربط بيتحفظوا كده — عمرهم ما بيتبعتوا للسيرفر."""
import base64
import ctypes
import ctypes.wintypes as wt
import sys

ENTROPY = b"MasterWE-agent-v1"


class _BLOB(ctypes.Structure):
    _fields_ = [("cbData", wt.DWORD), ("pbData", ctypes.POINTER(ctypes.c_char))]


def _blob(data: bytes):
    buf = ctypes.create_string_buffer(data, len(data))
    return _BLOB(len(data), ctypes.cast(buf, ctypes.POINTER(ctypes.c_char))), buf


def _bytes(b: _BLOB) -> bytes:
    out = ctypes.string_at(b.pbData, b.cbData)
    ctypes.windll.kernel32.LocalFree(b.pbData)
    return out


def protect(text: str) -> str:
    if not text:
        return ""
    if sys.platform != "win32":
        raise RuntimeError("التشفير ده على ويندوز بس")
    data, _k1 = _blob(text.encode("utf-8"))
    ent, _k2 = _blob(ENTROPY)
    out = _BLOB()
    if not ctypes.windll.crypt32.CryptProtectData(ctypes.byref(data), "MasterWE", ctypes.byref(ent), None, None, 0x1,
                                                  ctypes.byref(out)):
        raise RuntimeError("فشل التشفير")
    return "dpapi:" + base64.b64encode(_bytes(out)).decode()


def unprotect(token: str) -> str:
    if not token:
        return ""
    if not token.startswith("dpapi:"):
        raise RuntimeError("بيانات مش متشفرة")
    raw = base64.b64decode(token[6:])
    data, _k1 = _blob(raw)
    ent, _k2 = _blob(ENTROPY)
    out = _BLOB()
    if not ctypes.windll.crypt32.CryptUnprotectData(ctypes.byref(data), None, ctypes.byref(ent), None, None, 0x1,
                                                    ctypes.byref(out)):
        raise RuntimeError("مقدرتش أفك البيانات — اتحفظت على جهاز أو يوزر تاني؟ افتح الإعداد واكتبها تاني")
    return _bytes(out).decode("utf-8")
