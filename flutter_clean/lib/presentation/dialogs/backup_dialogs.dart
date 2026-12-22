// Encrypted backups: export every story, or import stories from a backup.
import 'package:flutter/material.dart';

import '../../core/errors.dart';
import '../controllers/workspace_controller.dart';
import '../widgets/common.dart';
import 'panel.dart';

Future<void> backupMenuPanel(BuildContext context, WorkspaceController c) {
  return showPanel(
    context,
    c,
    title: 'Encrypted Backup',
    body: (ctx, panel, rebuild) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      ActionRow('Export all stories', desc: 'Save as a Daypick .enc file', onTap: () {
        panel.close();
        _backupPanel(context, c, export: true);
      }),
      ActionRow('Import encrypted backup', desc: 'Compatible with local encrypted backups from the Mac app', onTap: () {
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
    title: export ? 'Export Encrypted Backup' : 'Import from Backup',
    fields: [
      const FieldSpec('pass', 'Passphrase', password: true, minLength: 12),
      if (export) const FieldSpec('repeat', 'Confirm passphrase', password: true),
    ],
    note: export
        ? 'All stories will be exported, without account credentials.'
        : 'Only stories that don’t exist on this computer will be added. If any ID is duplicated, the whole import is canceled.',
    submit: 'Choose File',
    onSubmit: (v, panel) async {
      if (export && v['pass'] != v['repeat']) throw AppError('The passphrases don’t match');
      final done = export ? await c.exportBackup(v['pass']!) : await c.importBackup(v['pass']!);
      if (done) {
        panel.close();
        c.toast('Done');
      }
    },
  );
}
