// Connecting to the notification server, setting up its sources and linking the user's accounts.
import 'package:flutter/material.dart';

import '../../core/errors.dart';
import '../../domain/entities/notice.dart';
import '../../domain/usecases/notifications/server_connection.dart';
import '../controllers/workspace_controller.dart';
import '../theme/palette.dart';
import '../widgets/common.dart';
import 'panel.dart';

/// Warns once about an address that would send passwords unencrypted; submitting again goes on.
class _HttpWarning {
  String? _seen;

  void check(WorkspaceController c, String address) {
    if (!isExposed(address) || _seen == address) return;
    _seen = address;
    throw InputError(c.t.addressIsNotEncrypted);
  }
}

Future<void> connectServerPanel(BuildContext context, WorkspaceController c) {
  final warning = _HttpWarning();
  return formPanel(
    context,
    c,
    title: c.t.connectServer,
    fields: [
      FieldSpec('url', c.t.serverAddress, initial: c.notices.connected ? c.notices.address : 'http://localhost:8090'),
      FieldSpec('code', c.t.accessCode, password: true),
    ],
    note: c.t.accessCodeNote,
    submit: c.t.connect,
    onSubmit: (v, panel) async {
      warning.check(c, v['url']!);
      await c.perform(() => c.notices.connect(v['url']!, v['code']!));
      panel.close();
      if (context.mounted) await sourcesPanel(context, c);
    },
  );
}

Future<void> sourcesPanel(BuildContext context, WorkspaceController c) async {
  final List<SourceStatus> sources;
  try {
    sources = await c.perform(c.notices.sources);
  } on AppError catch (e) {
    c.toastError(e);
    return;
  }
  if (!context.mounted) return;
  return showPanel(
    context,
    c,
    title: c.t.notificationSources,
    body: (ctx, panel, rebuild) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final s in sources)
        ActionRow(s.kind.label, desc: _state(c, s), onTap: () {
          panel.close();
          _sourcePanel(context, c, s);
        }),
      const SizedBox(height: 4),
      Text(c.t.serverConnectedTo(c.notices.address), style: TextStyle(color: ctx.pal.sub, fontSize: 12)),
      const SizedBox(height: 10),
      Soft(c.t.disconnectServer, () {
        panel.close();
        confirmPanel(
          context,
          c,
          title: c.t.disconnectServer,
          message: c.t.disconnectServerNote,
          action: c.t.disconnect,
          onConfirm: () => c.perform(c.notices.disconnect),
        );
      }, danger: true),
    ]),
  );
}

String _state(WorkspaceController c, SourceStatus s) => !s.connected
    ? c.t.sourceNotSetUp
    : s.failing
        ? c.t.sourceFailing
        : s.account.isEmpty
            ? c.t.linkYourAccountToGetNotifications
            : c.t.linkedAs(s.account);

Future<void> _sourcePanel(BuildContext context, WorkspaceController c, SourceStatus s) {
  final n = c.notices;
  final admin = n.user?.admin ?? false;
  final name = s.kind.label;

  /// Closes [panel], runs [action] and returns to the list.
  Future<void> run(PanelHandle panel, Future<void> Function() action) async {
    panel.close();
    try {
      await c.perform(action);
    } on AppError catch (e) {
      c.toastError(e);
    }
    if (context.mounted) await sourcesPanel(context, c);
  }

  return showPanel(
    context,
    c,
    title: name,
    body: (ctx, panel, rebuild) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (s.failing)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Text([c.t.sourceFailing, if (s.error.isNotEmpty) s.error].join('\n'), style: TextStyle(color: ctx.pal.red)),
        ),
      if (!s.connected && !admin) Text(c.t.askAnAdministrator(name), style: TextStyle(color: ctx.pal.sub)),
      if (s.connected)
        ActionRow(s.account.isEmpty ? c.t.linkMyAccount : c.t.changeMyAccount, desc: s.account, icon: Icons.person_outline,
            onTap: () {
          panel.close();
          _linkPanel(context, c, s.kind);
        }),
      if (s.connected && s.account.isNotEmpty)
        ActionRow(c.t.unlinkMyAccount, icon: Icons.link_off, onTap: () => run(panel, () => n.unlinkAccount(s.kind))),
      if (admin)
        ActionRow(
          s.connected ? c.t.changeSource : c.t.setUpSource,
          desc: s.setup?.watch.map((w) => w.name).join(', ') ?? '',
          icon: Icons.settings_outlined,
          onTap: () {
            panel.close();
            _setupPanel(context, c, s);
          },
        ),
      if (admin && s.connected) ...[
        const SizedBox(height: 4),
        Soft(c.t.removeSource, () {
          panel.close();
          confirmPanel(
            context,
            c,
            title: c.t.removeSource,
            message: c.t.removeSourceNote(name),
            action: c.t.removeSource,
            onConfirm: () => c.perform(() => n.removeSource(s.kind)),
          );
        }, danger: true),
      ],
    ]),
  );
}

Future<void> _linkPanel(BuildContext context, WorkspaceController c, SourceKind kind) {
  final zentao = kind == SourceKind.zentao;
  return formPanel(
    context,
    c,
    title: c.t.linkMyAccount,
    fields: [
      FieldSpec('account', zentao ? c.t.zentaoAccount : c.t.discordUserId),
      if (zentao) FieldSpec('pass', c.t.zentaoPasswordLabel, password: true),
    ],
    note: zentao ? c.t.zentaoLinkNote : c.t.discordLinkNote,
    submit: c.t.linkMyAccount,
    onSubmit: (v, panel) async {
      await c.perform(() => c.notices.linkAccount(kind, v['account']!.trim(), v['pass'] ?? ''));
      panel.close();
      if (context.mounted) await sourcesPanel(context, c);
    },
  );
}

/// First the address and credentials, then what to watch.
Future<void> _setupPanel(BuildContext context, WorkspaceController c, SourceStatus s) {
  final zentao = s.kind == SourceKind.zentao;
  final old = s.setup ?? const SourceSetup();
  final warning = _HttpWarning();
  return formPanel(
    context,
    c,
    title: s.kind.label,
    fields: [
      if (zentao) ...[
        FieldSpec('url', c.t.zentaoAddress, initial: old.url, hint: 'https://zentao.example.com'),
        FieldSpec('account', c.t.zentaoReaderAccount, initial: old.account),
      ],
      FieldSpec('hidden', zentao ? c.t.zentaoPasswordLabel : c.t.discordBotLabel,
          password: true, required: !s.connected, hint: s.connected ? c.t.leaveEmptyToKeep : null),
      if (zentao) FieldSpec('zone', c.t.zentaoTimezone, initial: old.timezone.isEmpty ? 'Asia/Shanghai' : old.timezone),
    ],
    note: zentao ? c.t.zentaoSetupNote : c.t.discordSetupNote,
    submit: c.t.continueLabel,
    onSubmit: (v, panel) async {
      if (zentao) warning.check(c, v['url']!);
      final setup = SourceSetup(
        url: v['url'] ?? '',
        account: v['account'] ?? '',
        timezone: (v['zone'] ?? '').trim(),
        secret: v['hidden']!,
        watch: old.watch,
      );
      final options = await c.perform(() => c.notices.sourceOptions(s.kind, setup));
      panel.close();
      if (context.mounted) await _watchPanel(context, c, s.kind, setup, options);
    },
  );
}

Future<void> _watchPanel(
    BuildContext context, WorkspaceController c, SourceKind kind, SourceSetup setup, List<SourceOption> options) {
  final zentao = kind == SourceKind.zentao;
  final chosen = {for (final w in setup.watch) w.id}.intersection({for (final o in options) o.id});
  return showPanel(
    context,
    c,
    title: zentao ? c.t.chooseProducts : c.t.chooseChannels,
    submit: options.isEmpty ? null : c.t.saveSource,
    body: (ctx, panel, rebuild) => options.isEmpty
        ? Text(zentao ? c.t.noProducts : c.t.noChannels, style: TextStyle(color: ctx.pal.sub))
        : Column(children: [
            for (final o in options)
              CheckboxListTile(
                value: chosen.contains(o.id),
                title: Text(o.name),
                dense: true,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                onChanged: (on) {
                  on! ? chosen.add(o.id) : chosen.remove(o.id);
                  rebuild();
                },
              ),
          ]),
    onSubmit: (panel) async {
      if (chosen.isEmpty) throw AppError(Problem.sourceWatchNeeded);
      final watch = [
        for (final o in options)
          if (chosen.contains(o.id)) o
      ];
      await c.perform(() => c.notices.saveSource(kind, setup.watching(watch)));
      panel.close();
      if (context.mounted) await sourcesPanel(context, c);
    },
  );
}
