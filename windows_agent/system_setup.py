"""ظبط الجهاز وقت التسطيب (بصلاحية الأدمن): السليب/الإسبات، التشغيل مع دخول الويندوز، والدخول الأوتوماتيك.
باسورد الويندوز بيتحفظ كـ LSA Secret (زي أداة Autologon بتاعة مايكروسوفت) — مش في ملف ولا في الريجستري كنص."""
import ctypes
import ctypes.wintypes as wt
import getpass
import os
import subprocess
import sys

TASK = "MasterWE Agent"


def _run(cmd):
    try:
        subprocess.run(cmd, check=False, capture_output=True, creationflags=0x08000000)
    except OSError:
        pass


def power():
    """السليب والإسبات مقفولين (على الكهربا والبطارية)"""
    for c in (["powercfg", "/change", "standby-timeout-ac", "0"], ["powercfg", "/change", "standby-timeout-dc", "0"],
              ["powercfg", "/change", "hibernate-timeout-ac", "0"], ["powercfg", "/change", "hibernate-timeout-dc", "0"],
              ["powercfg", "/hibernate", "off"]):
        _run(c)


def startup(exe):
    """البرنامج يشتغل مع دخول اليوزر (محتاج جلسة يوزر عشان كروم)"""
    user = os.environ.get("USERDOMAIN", "") + "\\" + getpass.getuser()
    _run(["schtasks", "/Create", "/F", "/TN", TASK, "/TR", f'"{exe}"', "/SC", "ONLOGON", "/RU", user, "/RL", "LIMITED",
          "/DELAY", "0000:30"])


def remove_startup():
    _run(["schtasks", "/Delete", "/F", "/TN", TASK])


class _LSA_UNICODE_STRING(ctypes.Structure):
    _fields_ = [("Length", wt.USHORT), ("MaximumLength", wt.USHORT), ("Buffer", wt.LPWSTR)]


class _LSA_OBJECT_ATTRIBUTES(ctypes.Structure):
    _fields_ = [("Length", wt.ULONG), ("RootDirectory", wt.HANDLE), ("ObjectName", ctypes.c_void_p),
                ("Attributes", wt.ULONG), ("SecurityDescriptor", ctypes.c_void_p),
                ("SecurityQualityOfService", ctypes.c_void_p)]


def _lsa_str(s):
    return _LSA_UNICODE_STRING(len(s) * 2, len(s) * 2 + 2, s)


def _store_lsa_secret(name, value):
    adv = ctypes.windll.advapi32
    attrs = _LSA_OBJECT_ATTRIBUTES()
    attrs.Length = ctypes.sizeof(attrs)
    handle = wt.HANDLE()
    st = adv.LsaOpenPolicy(None, ctypes.byref(attrs), 0x00000020 | 0x00000004, ctypes.byref(handle))
    if st != 0:
        raise RuntimeError(f"مقدرتش أفتح إعدادات الأمان (محتاج صلاحية أدمن) — كود {st}")
    try:
        key = _lsa_str(name)
        data = _lsa_str(value) if value else None
        st = adv.LsaStorePrivateData(handle, ctypes.byref(key), ctypes.byref(data) if data else None)
        if st != 0:
            raise RuntimeError(f"مقدرتش أحفظ باسورد الدخول — كود {st}")
    finally:
        adv.LsaClose(handle)


def autologon(user, password, domain=None):
    """دخول أوتوماتيك لليوزر ده عند تشغيل الجهاز"""
    import winreg
    domain = domain or os.environ.get("USERDOMAIN", "")
    _store_lsa_secret("DefaultPassword", password)
    k = winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, r"SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon", 0,
                       winreg.KEY_SET_VALUE | winreg.KEY_WOW64_64KEY)
    try:
        winreg.SetValueEx(k, "AutoAdminLogon", 0, winreg.REG_SZ, "1")
        winreg.SetValueEx(k, "DefaultUserName", 0, winreg.REG_SZ, user)
        winreg.SetValueEx(k, "DefaultDomainName", 0, winreg.REG_SZ, domain)
        try:
            winreg.DeleteValue(k, "DefaultPassword")   # لو كان متساب كنص من قبل كده
        except OSError:
            pass
    finally:
        winreg.CloseKey(k)


def browser():
    """لو كروم مش متسطب: Chromium الرسمي بتاع Playwright (من مايكروسوفت) — مرة واحدة"""
    chrome = [os.path.join(os.environ.get(v, ""), r"Google\Chrome\Application\chrome.exe")
              for v in ("ProgramFiles", "ProgramFiles(x86)", "LOCALAPPDATA")]
    if any(os.path.exists(p) for p in chrome):
        return "chrome"
    try:
        from playwright._impl._driver import compute_driver_executable, get_driver_env
        drv = compute_driver_executable()
        cmd = list(drv) if isinstance(drv, (list, tuple)) else [drv]
        subprocess.run(cmd + ["install", "chromium"], env=get_driver_env(), check=False, creationflags=0x08000000)
        return "chromium"
    except Exception as e:  # noqa
        return f"مقدرتش أنزّل المتصفح: {e}"


def run(argv):
    exe = sys.executable if getattr(sys, "frozen", False) else os.path.abspath(sys.argv[0])
    if "--uninstall" in argv:
        remove_startup()
        return
    power()
    startup(exe)
    browser()
