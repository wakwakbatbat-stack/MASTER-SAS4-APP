"""جرّب قراءة رسالة تحويل:  python3 test_sms.py "VF-Cash" "تم استلام مبلغ ..." ["قالب اختياري"]"""
import json, sys
from sms_parser import parse_sms
tpl = [{"id": 0, "method": "vodafone", "sender": "", "template": sys.argv[3]}] if len(sys.argv) > 3 else []
print(json.dumps(parse_sms(sys.argv[1], sys.argv[2], tpl), ensure_ascii=False, indent=2))
