import 'package:flutter/material.dart';

import 'app/dependencies.dart';
import 'core/errors.dart';
import 'data/platform/device_services_impl.dart';
import 'presentation/controllers/language_controller.dart';
import 'presentation/controllers/workspace_controller.dart';
import 'presentation/l10n/problem_text.dart';
import 'presentation/pages/daypick_app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final lang = LanguageController(await buildLanguages());
  try {
    final useCases = await buildDependencies(backupFiles: FileSelectorBackupFiles(() => lang.text.daypickEncryptedBackup));
    runApp(DaypickApp(WorkspaceController(useCases, lang)));
    lang.start();
  } on AppError catch (e) {
    runApp(StartupError(problemText(lang.text, e)));
  } catch (_) {
    runApp(StartupError(lang.text.unableToUnlockTheLocalWorkspace));
  }
}
