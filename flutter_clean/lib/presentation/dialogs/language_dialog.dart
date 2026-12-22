// Choosing the app's language. The list comes from the TMS.
import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/errors.dart';
import '../../domain/entities/language.dart';
import '../controllers/workspace_controller.dart';
import '../theme/palette.dart';
import '../widgets/common.dart';
import 'panel.dart';

Future<void> languagePanel(BuildContext context, WorkspaceController c) {
  final lang = c.lang;
  unawaited(lang.check());
  return showPanel(
    context,
    c,
    title: c.t.language,
    body: (ctx, panel, rebuild) => ListenableBuilder(
      listenable: lang,
      builder: (ctx, _) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final o in lang.choices)
          ActionRow(
            o.name,
            desc: o.code == lang.code
                ? c.t.languageInUse
                : lang.isOnDevice(o.code)
                    ? c.t.languageOnThisComputer
                    : c.t.languageWillBeDownloaded,
            icon: o.code == lang.code
                ? Icons.check
                : lang.isOnDevice(o.code)
                    ? Icons.chevron_right
                    : Icons.download_outlined,
            onTap: () {
              panel.close();
              unawaited(chooseLanguage(c, o));
            },
          ),
        Text(
          lang.checking
              ? c.t.checkingLanguages
              : lang.offline
                  ? c.t.languagesOffline
                  : c.t.translationsVersion('${lang.release}'),
          style: TextStyle(color: ctx.pal.sub, fontSize: 12),
        ),
      ]),
    ),
  );
}

Future<void> chooseLanguage(WorkspaceController c, LanguageOffer offer) async {
  try {
    await c.chooseLanguage(offer);
  } on AppError catch (e) {
    c.toastError(e);
  }
}
