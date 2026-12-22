// The DPK1 encrypted envelope, the same format the Mac app writes: 'DPK1', a 16-byte salt and a
// 12-byte nonce, then AES-256-GCM ciphertext and tag. The key comes from the passphrase (NFC
// normalized) with PBKDF2-SHA256, 600,000 rounds. The whole 32-byte header is authenticated.
import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:unorm_dart/unorm_dart.dart' as unorm;

import '../../core/config.dart';
import '../../core/errors.dart';
import '../../core/json.dart';
import '../../domain/repositories/envelope_cipher.dart';

const _passMessage = 'Enter a workspace passphrase of at least 12 characters.';

/// Checks the passphrase rule shared by sync and backups.
void checkPassphrase(dynamic pass) => check(pass is String && pass.trim().length >= 12, _passMessage);

class Dpk1Cipher implements EnvelopeCipher {
  const Dpk1Cipher();

  static Future<List<int>> _derive(String pass, List<int> salt) {
    final normalized = unorm.nfc(pass);
    // 600,000 rounds take a few seconds in Dart, so run them off the UI isolate.
    return Isolate.run(() async {
      final pbkdf2 = Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: 600000, bits: 256);
      final key = await pbkdf2.deriveKeyFromPassword(password: normalized, nonce: salt);
      return key.extractBytes();
    });
  }

  static Future<List<int>> _key(dynamic pass, List<int> salt) {
    checkPassphrase(pass);
    return _derive(pass as String, salt);
  }

  static Uint8List _randomBytes(int n) {
    final r = Random.secure();
    return Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));
  }

  static bool _hasMagic(Uint8List b) => b.length >= 4 && utf8.decode(b.sublist(0, 4), allowMalformed: true) == 'DPK1';

  @override
  Future<Uint8List> seal(dynamic payload, String passphrase) async {
    final clear = utf8.encode(jsonEncode({'version': 1, 'repos': payload}));
    check(clear.length + 48 <= encryptedSizeLimit, 'The workspace exceeds 32 MB.');
    final head = Uint8List.fromList([...utf8.encode('DPK1'), ..._randomBytes(28)]);
    final k = await _key(passphrase, head.sublist(4, 20));
    final box = await AesGcm.with256bits().encrypt(clear, secretKey: SecretKey(k), nonce: head.sublist(20), aad: head);
    return Uint8List.fromList([...head, ...box.cipherText, ...box.mac.bytes]);
  }

  @override
  Future<dynamic> open(Uint8List bytes, String passphrase) async {
    check(bytes.length > 48 && bytes.length <= encryptedSizeLimit && _hasMagic(bytes), 'Unsupported encryption format.');
    final k = await _key(passphrase, bytes.sublist(4, 20));
    final box = SecretBox(
      bytes.sublist(32, bytes.length - 16),
      nonce: bytes.sublist(20, 32),
      mac: Mac(bytes.sublist(bytes.length - 16)),
    );
    List<int> clear;
    try {
      clear = await AesGcm.with256bits().decrypt(box, secretKey: SecretKey(k), aad: bytes.sublist(0, 32));
    } catch (_) {
      throw AppError('The passphrase is incorrect or the encrypted file is damaged. Nothing was changed.');
    }
    final record = decodeJson(utf8.decode(clear));
    check(record is Map && record['version'] == 1 && record['repos'] != null);
    return record['repos'];
  }
}
