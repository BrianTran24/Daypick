import 'package:flutter/material.dart';

import 'app/dependencies.dart';
import 'core/errors.dart';
import 'data/platform/device_services_impl.dart';
import 'presentation/controllers/language_controller.dart';
import 'presentation/controllers/notifications_controller.dart';
import 'presentation/controllers/workspace_controller.dart';
import 'presentation/l10n/problem_text.dart';
import 'presentation/pages/daypick_app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final lang = LanguageController(await buildLanguages());
  try {
    final useCases = await buildDependencies(backupFiles: FileSelectorBackupFiles(() => lang.text.daypickEncryptedBackup));
    final notices = NotificationsController(await buildServerConnection(), useCases.links, lang);
    runApp(DaypickApp(WorkspaceController(useCases, lang, notices)));
    notices.start();
    lang.start();
  } on AppError catch (e) {
    runApp(StartupError(problemText(lang.text, e)));
  } catch (_) {
    runApp(StartupError(lang.text.unableToUnlockTheLocalWorkspace));
  }
}
