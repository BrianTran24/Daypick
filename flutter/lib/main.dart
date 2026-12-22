import 'package:flutter/material.dart';

import 'app_controller.dart';
import 'config.dart';
import 'model.dart';
import 'ui/app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    final controller = await AppController.start(githubClientId);
    runApp(DaypickApp(controller));
  } on AppError catch (e) {
    runApp(StartupError(e.message));
  } catch (_) {
    runApp(const StartupError(
        'Unable to unlock or read the local workspace. Sign in as the original user and check disk permissions. The original file was kept.'));
  }
}
