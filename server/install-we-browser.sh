#!/bin/bash
# تسطيب المتصفح الآلي لشحن باقات WE (مرة واحدة). محتاج نت على السيرفر وقت التسطيب بس.
set -e
APP=/opt/master-topup
export PLAYWRIGHT_BROWSERS_PATH=$APP/pw-browsers
echo "== 1) مكتبة playwright (آخر نسخة بتدعم Ubuntu 18.04)"
$APP/venv/bin/pip install -q "playwright==1.27.1"
echo "== 2) متصفح Chromium"
$APP/venv/bin/python -m playwright install chromium
echo "== 3) مكتبات النظام اللي المتصفح محتاجها"
$APP/venv/bin/python -m playwright install-deps chromium || apt-get install -y libnss3 libatk1.0-0 libatk-bridge2.0-0 libcups2 libxkbcommon0 libxcomposite1 libxdamage1 libxrandr2 libgbm1 libpango-1.0-0 libasound2
echo "== 4) تجربة تشغيل"
$APP/venv/bin/python - <<'PY'
from playwright.sync_api import sync_playwright
with sync_playwright() as p:
    b = p.chromium.launch(headless=True, args=["--no-sandbox"])
    pg = b.new_page(); pg.set_content("<p>ok</p>"); print("Chromium شغال ✓", b.version); b.close()
PY
systemctl restart master-topup
echo "تمام ✓ — اقفل النت عن السيرفر تاني من الميكروتيك"
