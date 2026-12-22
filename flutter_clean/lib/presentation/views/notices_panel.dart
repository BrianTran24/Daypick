import 'package:flutter/material.dart';

import '../../core/dates.dart';
import '../../core/errors.dart';
import '../../domain/entities/notice.dart';
import '../controllers/workspace_controller.dart';
import '../dialogs/source_dialogs.dart';
import '../theme/palette.dart';
import '../widgets/common.dart';

/// Opens and closes the panel; shows how many groups are unread.
class NoticesBell extends StatelessWidget {
  const NoticesBell(this.c, {super.key});
  final WorkspaceController c;

  @override
  Widget build(BuildContext context) {
    final n = c.notices;
    return ListenableBuilder(
      listenable: n,
      builder: (context, _) => Badge(
        isLabelVisible: n.unread > 0,
        label: Text(n.unread > 99 ? '99+' : '${n.unread}'),
        backgroundColor: context.pal.brand,
        offset: const Offset(-2, 2),
        child: IconBtn(
          n.panelOpen ? Icons.notifications : Icons.notifications_none,
          n.unread > 0 ? c.t.notificationsUnread('${n.unread}') : c.t.notifications,
          n.toggle,
          color: n.panelOpen ? context.pal.orange : null,
        ),
      ),
    );
  }
}

/// The notifications of every connected source, newest first.
class NoticesPanel extends StatelessWidget {
  const NoticesPanel(this.c, {super.key});
  final WorkspaceController c;

  Future<void> _guard(Future<void> Function() action) async {
    try {
      await action();
    } on AppError catch (e) {
      c.toastError(e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final n = c.notices;
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 14, 14, 14),
      child: Material(
        color: p.side,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: ListenableBuilder(
          listenable: n,
          builder: (context, _) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 6, 4),
              child: Row(children: [
                Expanded(child: Text(c.t.notifications, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700))),
                if (n.connected) ...[
                  IconBtn(Icons.done_all, c.t.markAllAsRead, n.items.any((x) => x.unread) ? () => _guard(n.markAllRead) : null),
                  IconBtn(Icons.tune, c.t.notificationSources, () => sourcesPanel(context, c)),
                ],
                IconBtn(Icons.close, c.t.close, n.toggle),
              ]),
            ),
            if (n.connected)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Row(children: [
                  _Filter(c.t.allNotifications, !n.unreadOnly, () => n.showUnreadOnly(false)),
                  const SizedBox(width: 6),
                  _Filter(c.t.unreadNotifications, n.unreadOnly, () => n.showUnreadOnly(true)),
                ]),
              ),
            if (n.connected && (n.offline || n.rejected))
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(n.rejected ? c.t.notificationCodeRejected : c.t.notificationsReconnecting,
                    style: TextStyle(color: p.red, fontSize: 12)),
              ),
            Expanded(child: _content(context)),
          ]),
        ),
      ),
    );
  }

  Widget _content(BuildContext context) {
    final n = c.notices;
    if (!n.connected || n.rejected) {
      return _Empty(
        n.connected ? '' : c.t.connectServerToGetNotifications,
        action: Soft(c.t.connectServer, () => connectServerPanel(context, c), primary: true),
      );
    }
    if (n.items.isEmpty) {
      if (n.loading) {
        return const Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)));
      }
      return _Empty(
        n.offline
            ? ''
            : n.unreadOnly
                ? c.t.nothingUnread
                : c.t.noNotificationsYet,
        action: n.unreadOnly ? null : Soft(c.t.notificationSources, () => sourcesPanel(context, c)),
      );
    }
    return ListView(padding: const EdgeInsets.fromLTRB(8, 0, 8, 12), children: [
      for (final x in n.items) _NoticeRow(x, c.t.unreadNotifications, () => _guard(() => n.open(x))),
      if (n.hasMore) Center(child: TextButton(onPressed: n.loading ? null : n.loadMore, child: Text(c.t.showOlder))),
    ]);
  }
}

class _Filter extends StatelessWidget {
  const _Filter(this.label, this.on, this.onTap);
  final String label;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Material(
      color: on ? p.on : p.soft,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          child: Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: on ? p.orange : p.sub)),
        ),
      ),
    );
  }
}

class _NoticeRow extends StatelessWidget {
  const _NoticeRow(this.x, this.unreadLabel, this.onTap);
  final Notice x;
  final String unreadLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final source = SourceKind.values.where((k) => k.name == x.source).firstOrNull?.label ?? x.source;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: x.unread ? Semantics(label: unreadLabel, child: Dot(p.brand, size: 8)) : const SizedBox(width: 8),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text.rich(
                TextSpan(children: [
                  for (final s in x.parts)
                    TextSpan(text: s.text, style: s.strong ? const TextStyle(fontWeight: FontWeight.w700) : null),
                ]),
                style: TextStyle(fontSize: 13, color: x.unread ? p.fg : p.sub),
              ),
              const SizedBox(height: 2),
              Text('$source · ${_when(x.time)}', style: TextStyle(fontSize: 11, color: p.sub)),
            ]),
          ),
        ]),
      ),
    );
  }

  /// The time today, the date otherwise.
  static String _when(DateTime t) =>
      dateKey(t) == day() ? '${'${t.hour}'.padLeft(2, '0')}:${'${t.minute}'.padLeft(2, '0')}' : dateKey(t);
}

class _Empty extends StatelessWidget {
  const _Empty(this.text, {this.action});
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(children: [
            if (text.isNotEmpty) Text(text, textAlign: TextAlign.center, style: TextStyle(color: context.pal.sub)),
            if (action != null) ...[const SizedBox(height: 14), action!],
          ]),
        ),
      );
}
