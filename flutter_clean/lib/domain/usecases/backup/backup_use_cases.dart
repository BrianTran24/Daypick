import 'dart:typed_data';

import '../../../core/dates.dart';
import '../../../core/errors.dart';
import '../../entities/story_line.dart';
import '../../repositories/device_services.dart';
import '../../repositories/envelope_cipher.dart';
import '../../rules/validation.dart';
import '../../session/workspace_session.dart';

/// Saves every story, without account credentials, as an encrypted .enc file the Mac app opens.
class ExportBackup {
  ExportBackup(this._session, this._cipher, this._files);
  final WorkspaceSession _session;
  final EnvelopeCipher _cipher;
  final BackupFiles _files;

  /// Returns false if the user canceled.
  Future<bool> call(String passphrase) async {
    final bytes = await _cipher.seal(_session.snapshot.rawLines, passphrase);
    return _files.save('Daypick-${day()}.enc', bytes);
  }
}

/// Adds the stories of an encrypted backup. Stories that already exist are never overwritten: if any
/// id is taken, nothing is imported.
class ImportBackup {
  ImportBackup(this._session, this._cipher, this._files);
  final WorkspaceSession _session;
  final EnvelopeCipher _cipher;
  final BackupFiles _files;

  /// Asks for the backup file. Returns null if the user canceled.
  Future<Uint8List?> chooseFile() => _files.open();

  Future<void> call(Uint8List bytes, String passphrase) => _session.run((d) async {
        final imported = validate(await _cipher.open(bytes, passphrase)).cast<Map<String, dynamic>>();
        final lines = d.workspace.rawLines;
        final taken = <dynamic>{for (final a in lines) ...[a['id'], storyIdOf(a)]};
        check(!imported.any((a) => taken.contains(a['id']) || taken.contains(storyIdOf(a))),
            'The backup contains story IDs that already exist on this computer. The import was stopped and nothing was overwritten.');
        lines.addAll(imported);
        d.workspace.selected = imported.first['id'] as String;
        d.commit();
      });
}
