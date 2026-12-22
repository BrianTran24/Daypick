// Encrypted local workspace file. The workspace holds the GitHub token and repository passphrases,
// so it is stored encrypted with AES-256-GCM ('DPF1', nonce, ciphertext, tag). The random key lives
// in the operating system's secure store (Windows Credential Manager / macOS Keychain) and never
// next to the file.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/errors.dart';
import '../../core/json.dart';
import '../../domain/repositories/workspace_store.dart';
import '../../domain/rules/validation.dart';

const _unlockFailed =
    'Unable to unlock the local workspace. Sign in as the original user and check disk permissions. The original file was kept.';

/// Keeps the workspace key in the system's secure store.
abstract interface class KeyVault {
  Future<String?> read(String name);
  Future<void> write(String name, String value);
}

class SecureStorageKeyVault implements KeyVault {
  const SecureStorageKeyVault();
  static const _storage = FlutterSecureStorage();
  @override
  Future<String?> read(String name) => _storage.read(key: name);
  @override
  Future<void> write(String name, String value) => _storage.write(key: name, value: value);
}

class EncryptedWorkspaceStore implements WorkspaceStore {
  EncryptedWorkspaceStore._(this._file, this._key);

  final File _file;
  final List<int> _key;
  static const _keyName = 'daypick.workspace.key';
  static const _magic = [0x44, 0x50, 0x46, 0x31]; // 'DPF1'

  /// Opens the store in the application support folder.
  static Future<EncryptedWorkspaceStore> open({KeyVault vault = const SecureStorageKeyVault(), Directory? folder}) async {
    final dir = folder ?? await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    final file = File(p.join(dir.path, 'workspace.dat'));
    var stored = await vault.read(_keyName);
    if (stored == null) {
      // A workspace file without its key can't be read, so never overwrite one silently.
      if (await file.exists()) throw AppError(_unlockFailed);
      final r = Random.secure();
      stored = base64.encode(List.generate(32, (_) => r.nextInt(256)));
      await vault.write(_keyName, stored);
    }
    return EncryptedWorkspaceStore._(file, base64.decode(stored));
  }

  @override
  Future<Json?> load() async {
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
      final data = decodeJson(utf8.decode(clear)) as Json;
      validate(data['lines']);
      return data;
    } on AppError {
      rethrow;
    } catch (_) {
      throw AppError(_unlockFailed);
    }
  }

  bool _startsWithMagic(Uint8List b) {
    for (var i = 0; i < 4; i++) {
      if (b[i] != _magic[i]) return false;
    }
    return true;
  }

  @override
  Future<void> save(Json workspace) async {
    final nonce = AesGcm.with256bits().newNonce();
    final box = await AesGcm.with256bits()
        .encrypt(utf8.encode(jsonEncode(workspace)), secretKey: SecretKey(_key), nonce: nonce, aad: _magic);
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
