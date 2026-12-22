import 'dart:typed_data';

/// The encrypted file format shared with the Mac app (DPK1), used for sync snapshots and backups.
abstract interface class EnvelopeCipher {
  /// Encrypts [payload] (story lines, or a repository catalog) with [passphrase].
  Future<Uint8List> seal(dynamic payload, String passphrase);

  /// Decrypts a file made by [seal] and returns its payload.
  Future<dynamic> open(Uint8List bytes, String passphrase);
}
