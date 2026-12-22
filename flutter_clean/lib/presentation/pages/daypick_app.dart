import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import '../controllers/workspace_controller.dart';
import '../theme/palette.dart';
import 'home_page.dart';

class DaypickApp extends StatelessWidget {
  const DaypickApp(this.c, {super.key});
  final WorkspaceController c;

  /// Flutter's own texts (date picker, tooltips) stay in English for languages Flutter doesn't have.
  Locale get _locale => GlobalMaterialLocalizations.delegate.isSupported(c.lang.locale) ? c.lang.locale : const Locale('en');

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([c, c.lang]),
      builder: (context, _) => MaterialApp(
        title: 'Daypick',
        debugShowCheckedModeBanner: false,
        theme: (c.dark ? Palette.darkTheme : Palette.light).theme,
        locale: _locale,
        supportedLocales: [_locale],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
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
