// Encrypted local workspace file. The workspace holds the GitHub token and repository passphrases,
// so it is stored encrypted with AES-256-GCM. The random key lives in the operating system's secure
// store (Windows Credential Manager / macOS Keychain) and never next to the file.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'model.dart';

class LocalStore {
  LocalStore._(this._file, this._key);
  final File _file;
  final List<int> _key;
  static const _keyName = 'daypick.workspace.key';
  static const _magic = [0x44, 0x50, 0x46, 0x31]; // 'DPF1'

  static Future<LocalStore> open() async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    const secure = FlutterSecureStorage();
    final file = File(p.join(dir.path, 'workspace.dat'));
    var stored = await secure.read(key: _keyName);
    if (stored == null) {
      // A workspace file without its key can't be read, so never overwrite one silently.
      if (await file.exists()) {
        throw AppError(
            'Unable to unlock the local workspace. Sign in as the original user and check disk permissions. The original file was kept.');
      }
      final r = Random.secure();
      stored = base64.encode(List.generate(32, (_) => r.nextInt(256)));
      await secure.write(key: _keyName, value: stored);
    }
    return LocalStore._(file, base64.decode(stored));
  }

  /// The saved workspace, or null on first launch.
  Future<Map<String, dynamic>?> load() async {
    if (!await _file.exists()) return null;
    final bytes = await _file.readAsBytes();
    if (bytes.length < 4 + 12 + 16 || !_startsWithMagic(bytes)) {
      throw AppError('The local workspace file is damaged. The original file was kept.');
    }
    final box = SecretBox(
      bytes.sublist(16, bytes.length - 16),
      nonce: bytes.sublist(4, 16),
      mac: Mac(bytes.sublist(bytes.length - 16)),
    );
    try {
      final clear = await AesGcm.with256bits().decrypt(box, secretKey: SecretKey(_key), aad: _magic);
      final data = decodeJson(utf8.decode(clear)) as Map<String, dynamic>;
      validate(data['lines']);
      return data;
    } on AppError {
      rethrow;
    } catch (_) {
      throw AppError(
          'Unable to unlock the local workspace. Sign in as the original user and check disk permissions. The original file was kept.');
    }
  }

  bool _startsWithMagic(Uint8List b) {
    for (var i = 0; i < 4; i++) {
      if (b[i] != _magic[i]) return false;
    }
    return true;
  }

  Future<void> save(Map<String, dynamic> state) async {
    final nonce = AesGcm.with256bits().newNonce();
    final box = await AesGcm.with256bits()
        .encrypt(utf8.encode(jsonEncode(state)), secretKey: SecretKey(_key), nonce: nonce, aad: _magic);
    final bytes = Uint8List.fromList([..._magic, ...nonce, ...box.cipherText, ...box.mac.bytes]);
    final tmp = File('${_file.path}.tmp');
    try {
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(_file.path);
    } catch (_) {
      throw AppError('Save failed. Check disk space and write permissions.');
    }
  }
}
