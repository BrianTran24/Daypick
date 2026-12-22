import 'dart:typed_data';

/// Files the user picks for encrypted backups.
abstract interface class BackupFiles {
  /// Asks where to save and writes [bytes]. Returns false if the user canceled.
  Future<bool> save(String suggestedName, Uint8List bytes);

  /// Asks for a backup file and reads it. Returns null if the user canceled.
  Future<Uint8List?> open();
}

/// Opens web pages in the system browser.
abstract interface class LinkLauncher {
  Future<void> open(Uri uri);
}
