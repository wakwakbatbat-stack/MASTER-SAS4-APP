"""فك تشفير payload من لوحة SAS4 عشان تعرف شكل طلب الإيداع الصحيح.
الاستخدام:  python3 decrypt_payload.py "U2FsdGVkX1..."
"""
import sys
from sas_client import decrypt
print(decrypt(sys.argv[1]))
