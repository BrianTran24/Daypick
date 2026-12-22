import 'package:flutter/material.dart';

import '../app_controller.dart';
import 'home.dart';
import 'theme.dart';

class DaypickApp extends StatelessWidget {
  const DaypickApp(this.c, {super.key});
  final AppController c;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) => MaterialApp(
        title: 'Daypick',
        debugShowCheckedModeBanner: false,
        theme: (c.dark ? Palette.darkTheme : Palette.light).theme,
        home: HomePage(c),
      ),
    );
  }
}

/// Shown when the local workspace can't be opened. The original file is never overwritten.
class StartupError extends StatelessWidget {
  const StartupError(this.message, {super.key});
  final String message;
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Daypick',
        debugShowCheckedModeBanner: false,
        theme: Palette.light.theme,
        home: Scaffold(
          body: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Text(message, textAlign: TextAlign.center, style: const TextStyle(fontSize: 16)),
            ),
          ),
        ),
      );
}
