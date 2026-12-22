import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/config.dart';
import '../../core/errors.dart';
import '../../domain/repositories/device_services.dart';

/// Backup files chosen with the system open and save dialogs.
class FileSelectorBackupFiles implements BackupFiles {
  const FileSelectorBackupFiles(this.typeName);

  /// The name of the file type in the dialogs, in the app's language.
  final String Function() typeName;

  XTypeGroup get _backupType => XTypeGroup(label: typeName(), extensions: const ['enc']);

  @override
  Future<bool> save(String suggestedName, Uint8List bytes) async {
    final target = await getSaveLocation(suggestedName: suggestedName, acceptedTypeGroups: [_backupType]);
    if (target == null) return false;
    try {
      await File(target.path).writeAsBytes(bytes, flush: true);
    } catch (_) {
      throw AppError(Problem.saveFailedCheckDiskSpaceAnd);
    }
    return true;
  }

  @override
  Future<Uint8List?> open() async {
    final file = await openFile(acceptedTypeGroups: [_backupType]);
    if (file == null) return null;
    check(await file.length() <= encryptedSizeLimit, Problem.theBackupExceeds32Mb);
    return file.readAsBytes();
  }
}

class UrlLinkLauncher implements LinkLauncher {
  const UrlLinkLauncher();

  @override
  Future<void> open(Uri uri) async {
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }
}
