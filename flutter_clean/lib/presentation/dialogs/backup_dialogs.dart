// Encrypted backups: export every story, or import stories from a backup.
import 'package:flutter/material.dart';

import '../controllers/workspace_controller.dart';
import '../widgets/common.dart';
import 'panel.dart';

Future<void> backupMenuPanel(BuildContext context, WorkspaceController c) {
  return showPanel(
    context,
    c,
    title: c.t.encryptedBackup,
    body: (ctx, panel, rebuild) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      ActionRow(c.t.exportAllStories, desc: c.t.saveAsADaypickEncFile, onTap: () {
        panel.close();
        _backupPanel(context, c, export: true);
      }),
      ActionRow(c.t.importEncryptedBackup, desc: c.t.compatibleWithLocalEncryptedBackupsFrom, onTap: () {
        panel.close();
        _backupPanel(context, c, export: false);
      }),
    ]),
  );
}

Future<void> _backupPanel(BuildContext context, WorkspaceController c, {required bool export}) {
  return formPanel(
    context,
    c,
    title: export ? c.t.exportEncryptedBackup : c.t.importFromBackup,
    fields: [
      FieldSpec('pass', c.t.passphraseLabel, password: true, minLength: 12),
      if (export) FieldSpec('repeat', c.t.confirmPassphraseLabel, password: true),
    ],
    note: export
        ? c.t.allStoriesWillBeExportedWithout
        : c.t.onlyStoriesThatDonTExist,
    submit: c.t.chooseFile,
    onSubmit: (v, panel) async {
      if (export && v['pass'] != v['repeat']) throw InputError(c.t.thePassphrasesDonTMatch);
      final done = export ? await c.exportBackup(v['pass']!) : await c.importBackup(v['pass']!);
      if (done) {
        panel.close();
        c.toast(c.t.done);
      }
    },
  );
}
