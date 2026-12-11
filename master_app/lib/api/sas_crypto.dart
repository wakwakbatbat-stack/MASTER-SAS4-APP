import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:encrypt/encrypt.dart' as enc;

/// تشفير متوافق مع CryptoJS.AES.encrypt(text, passphrase) اللي بتستخدمه واجهة SAS4.
/// الناتج: Base64("Salted__" + salt(8) + ciphertext) — مفتاح AES-256-CBC مشتق بـ EVP_BytesToKey (MD5).
class SasCrypto {
  static const String passphrase = 'abcdefghijuklmno0123456789012345';

  static String encryptJson(Map<String, dynamic> data) => encryptText(jsonEncode(data));

  static String encryptText(String plain) {
    final rnd = Random.secure();
    final salt = Uint8List.fromList(List<int>.generate(8, (_) => rnd.nextInt(256)));
    final keyIv = _deriveKeyIv(salt);
    final encrypter = enc.Encrypter(enc.AES(keyIv.$1, mode: enc.AESMode.cbc));
    final cipher = encrypter.encrypt(plain, iv: keyIv.$2).bytes;
    return base64.encode(<int>[...utf8.encode('Salted__'), ...salt, ...cipher]);
  }

  static String decryptText(String b64) {
    final raw = base64.decode(b64);
    if (raw.length < 16 || utf8.decode(raw.sublist(0, 8), allowMalformed: true) != 'Salted__') {
      throw const FormatException('not a CryptoJS payload');
    }
    final salt = Uint8List.fromList(raw.sublist(8, 16));
    final keyIv = _deriveKeyIv(salt);
    final encrypter = enc.Encrypter(enc.AES(keyIv.$1, mode: enc.AESMode.cbc));
    return encrypter.decrypt(enc.Encrypted(Uint8List.fromList(raw.sublist(16))), iv: keyIv.$2);
  }

  static (enc.Key, enc.IV) _deriveKeyIv(Uint8List salt) {
    final pass = utf8.encode(passphrase);
    final derived = <int>[];
    List<int> block = <int>[];
    while (derived.length < 48) {
      block = md5.convert(<int>[...block, ...pass, ...salt]).bytes;
      derived.addAll(block);
    }
    return (
      enc.Key(Uint8List.fromList(derived.sublist(0, 32))),
      enc.IV(Uint8List.fromList(derived.sublist(32, 48))),
    );
  }
}
