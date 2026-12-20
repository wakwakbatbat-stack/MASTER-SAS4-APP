"""إعدادات البرنامج: %LOCALAPPDATA%\\MasterWE\\config.json — الحاجات الحساسة متشفرة بـ DPAPI."""
import json
import os

import secure

APP_DIR = os.path.join(os.environ.get("LOCALAPPDATA") or os.path.expanduser("~"), "MasterWE")
CFG_PATH = os.path.join(APP_DIR, "config.json")
CHROME_DIR = os.path.join(APP_DIR, "chrome-profile")
LOG_PATH = os.path.join(APP_DIR, "agent.log")
SHOTS_DIR = os.path.join(APP_DIR, "shots")
LEARNED_PATH = os.path.join(APP_DIR, "learned.json")
SECRET_FIELDS = ("agent_key", "we_password", "claude_key")


def load():
    try:
        with open(CFG_PATH, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


def save(cfg):
    os.makedirs(APP_DIR, exist_ok=True)
    tmp = CFG_PATH + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(cfg, f, ensure_ascii=False, indent=1)
    os.replace(tmp, CFG_PATH)


def secret(cfg, name):
    return secure.unprotect(cfg.get(name) or "")


def card_cvv(card):
    return secure.unprotect(card.get("cvv") or "")


def public_cards(cfg):
    """الكروت من غير CVV — ده اللي بيتبعت للسيرفر عشان ترتيب الدفع"""
    return [{"slot": c.get("slot"), "label": c.get("label"), "last4": c.get("last4")}
            for c in cfg.get("cards") or [] if c.get("slot")]


def learned():
    try:
        with open(LEARNED_PATH, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


def save_learned(d):
    os.makedirs(APP_DIR, exist_ok=True)
    with open(LEARNED_PATH, "w", encoding="utf-8") as f:
        json.dump(d, f, ensure_ascii=False, indent=1)
