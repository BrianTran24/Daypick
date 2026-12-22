import 'package:flutter/material.dart';

import 'app/dependencies.dart';
import 'core/errors.dart';
import 'presentation/controllers/workspace_controller.dart';
import 'presentation/pages/daypick_app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    final useCases = await buildDependencies();
    runApp(DaypickApp(WorkspaceController(useCases)));
  } on AppError catch (e) {
    runApp(StartupError(e.message));
  } catch (_) {
    runApp(const StartupError(
        'Unable to unlock or read the local workspace. Sign in as the original user and check disk permissions. The original file was kept.'));
  }
}
