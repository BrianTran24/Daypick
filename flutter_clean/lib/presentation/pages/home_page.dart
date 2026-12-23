import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/errors.dart';
import '../../domain/entities/language.dart';
import '../../domain/entities/story_line.dart';
import '../controllers/workspace_controller.dart';
import '../dialogs/account_dialogs.dart';
import '../dialogs/backup_dialogs.dart';
import '../dialogs/language_dialog.dart';
import '../dialogs/repository_dialogs.dart';
import '../dialogs/story_dialogs.dart';
import '../dialogs/task_editor.dart';
import '../theme/palette.dart';
import '../views/board_view.dart';
import '../views/calendar_view.dart';
import '../views/graph_view.dart';
import '../views/heat_view.dart';
import '../views/notices_panel.dart';
import '../widgets/common.dart';

const _viewIcons = {
  ViewMode.board: Icons.view_column_outlined,
  ViewMode.graph: Icons.account_tree_outlined,
  ViewMode.heat: Icons.grid_view,
  ViewMode.calendar: Icons.calendar_month_outlined,
};

class HomePage extends StatelessWidget {
  const HomePage(this.c, {super.key});
  final WorkspaceController c;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyN, control: true): () => openEditor(context, c),
        const SingleActivator(LogicalKeyboardKey.keyN, meta: true): () => openEditor(context, c),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: Stack(children: [
            AbsorbPointer(
              absorbing: c.busy > 0,
              child: ListenableBuilder(
                listenable: c.notices,
                builder: (context, _) {
                  final notices = c.notices.panelOpen;
                  // A narrow window has no room for both panels, so the sidebar returns when the other closes.
                  final sidebar = !notices || MediaQuery.sizeOf(context).width >= 1500;
                  return Row(children: [
                    Visibility(
                      visible: sidebar,
                      maintainState: true,
                      child: SizedBox(width: 268, child: _Sidebar(c)),
                    ),
                    if (sidebar) VerticalDivider(width: 1, color: p.line),
                    Expanded(key: const ValueKey('workspace'), child: _Workspace(c)),
                    if (notices) SizedBox(width: 340, child: NoticesPanel(c)),
                  ]);
                },
              ),
            ),
            if (c.busy > 0) const Positioned(top: 0, left: 0, right: 0, child: LinearProgressIndicator(minHeight: 3)),
            if (c.toastText == null && c.lang.suggestion != null) _LanguageSuggestion(c, c.lang.suggestion!),
            if (c.toastText != null)
              Positioned(
                bottom: 24,
                left: 0,
                right: 0,
                child: Center(
                  child: Material(
                    color: p.fg,
                    borderRadius: BorderRadius.circular(10),
                    elevation: 6,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 560),
                        child: Text(c.toastText!, style: TextStyle(color: p.card)),
                      ),
                    ),
                  ),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar(this.c);
  final WorkspaceController c;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final current = c.current;
    final conn = c.conn;
    return Container(
      color: p.side,
      padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 4, 4, 14),
          child: Text(c.viewTitles[c.mode]!, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: p.orange)),
        ),
        Material(
          color: p.soft,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => storiesPanel(context, c),
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Row(children: [
                Icon(Icons.menu_book_outlined, size: 18, color: p.orange),
                const SizedBox(width: 8),
                Expanded(child: Text(current.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700))),
                Icon(Icons.more_horiz, size: 18, color: p.sub),
              ]),
            ),
          ),
        ),
        const SizedBox(height: 14),
        Row(children: [
          Expanded(child: Text(c.t.mainLinesAndBranches, style: TextStyle(color: p.sub, fontSize: 12, fontWeight: FontWeight.w600))),
          IconBtn(Icons.add, c.t.newMainLine, () => namesForm(context, c, kind: NameKind.mainLine, title: c.t.newMainLine2)),
        ]),
        Expanded(
          child: ListView(children: [
            for (final l in c.storyLines) ...[
              _TreeRow(
                label: c.lineTitle(l),
                count: l.taskCount,
                on: l.id == current.id && c.branch == Branch.mainId,
                dot: p.brand,
                onTap: () => _go(c, l.id),
              ),
              for (final b in l.branches.skip(1))
                _TreeRow(
                  label: b.name,
                  count: b.ownTasks.length,
                  on: l.id == current.id && c.branch == b.id,
                  dot: p.branch((b.colorSlot ?? 1) % 5),
                  indent: 18,
                  onTap: () => _go(c, l.id, b.id),
                ),
            ],
            const SizedBox(height: 6),
            TextButton.icon(
              onPressed: () => namesForm(context, c, kind: NameKind.branch, title: c.t.newBranch),
              icon: const Icon(Icons.add, size: 16),
              label: Text(c.t.newBranch2),
              style: TextButton.styleFrom(alignment: Alignment.centerLeft, foregroundColor: p.sub),
            ),
          ]),
        ),
        _SideButton(Icons.link, conn?.name ?? c.t.linkRepository, () => reposPanel(context, c)),
        _SideButton(Icons.archive_outlined, c.t.encryptedBackup, () => backupMenuPanel(context, c)),
        _SideButton(Icons.language, c.lang.name, () => languagePanel(context, c)),
        _SideButton(Icons.person_outline, c.user != null ? '@${c.user!.login}' : c.t.signInToGithub, () => accountPanel(context, c)),
      ]),
    );
  }

  Future<void> _go(WorkspaceController c, String id, [String branch = Branch.mainId]) async {
    try {
      await c.changeLine(id, branch);
    } on AppError catch (e) {
      c.toastError(e);
    }
  }
}

class _TreeRow extends StatelessWidget {
  const _TreeRow({required this.label, required this.count, required this.on, required this.dot, required this.onTap, this.indent = 0});
  final String label;
  final int count;
  final bool on;
  final Color dot;
  final double indent;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Padding(
      padding: EdgeInsets.only(left: indent, bottom: 2),
      child: Material(
        color: on ? p.on : Colors.transparent,
        borderRadius: BorderRadius.circular(9),
        child: InkWell(
          borderRadius: BorderRadius.circular(9),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(children: [
              Dot(dot, size: indent > 0 ? 8 : 10),
              const SizedBox(width: 9),
              Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: on ? p.orange : p.fg, fontWeight: on ? FontWeight.w700 : FontWeight.w500))),
              Text('$count', style: TextStyle(color: p.sub, fontSize: 12)),
            ]),
          ),
        ),
      ),
    );
  }
}

class _SideButton extends StatelessWidget {
  const _SideButton(this.icon, this.label, this.onTap);
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return InkWell(
      borderRadius: BorderRadius.circular(9),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
        child: Row(children: [
          Icon(icon, size: 18, color: p.sub),
          const SizedBox(width: 10),
          Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis)),
        ]),
      ),
    );
  }
}

class _Workspace extends StatelessWidget {
  const _Workspace(this.c);
  final WorkspaceController c;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final link = c.link;
    final items = c.items;
    final done = items.where((x) => x.task.done).length;
    final branchTitle = c.branch == Branch.mainId ? c.lineTitle(c.current) : c.currentBranch.name;
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 14, 24, 6),
        child: Row(children: [
          for (final m in ViewMode.values)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Tooltip(
                message: c.viewTitles[m]!,
                child: Material(
                  color: c.mode == m ? p.on : p.soft,
                  borderRadius: BorderRadius.circular(9),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(9),
                    onTap: () => c.setMode(m),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      child: Row(children: [
                        Icon(_viewIcons[m], size: 18, color: c.mode == m ? p.orange : p.sub),
                        if (c.mode == m) ...[const SizedBox(width: 6), Text(c.viewTitles[m]!, style: TextStyle(color: p.orange, fontWeight: FontWeight.w700))],
                      ]),
                    ),
                  ),
                ),
              ),
            ),
          const Spacer(),
          IconBtn(Icons.dark_mode_outlined, c.t.toggleAppearance, () => _guard(c, c.toggleTheme)),
          Soft(link?.dirty == true ? c.t.syncPending : c.t.sync, () async {
            try {
              if (link != null) {
                await c.syncStory(link);
              } else {
                await reposPanel(context, c);
              }
            } on AppError catch (e) {
              c.toastError(e);
            }
          }, icon: Icons.sync),
          const SizedBox(width: 4),
          NoticesBell(c),
          const SizedBox(width: 8),
          InkWell(
            customBorder: const CircleBorder(),
            onTap: () => accountPanel(context, c),
            child: CircleAvatar(
              radius: 16,
              backgroundColor: p.brand,
              child: c.user != null
                  ? Text(c.user!.login.substring(0, 1).toUpperCase(), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700))
                  : const Icon(Icons.person_outline, size: 18, color: Colors.white),
            ),
          ),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 6, 24, 10),
        child: LayoutBuilder(builder: (context, box) {
          final title = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${c.current.name}  /  ${link != null ? c.t.shared2 : c.t.local}', style: TextStyle(color: p.sub, fontSize: 12)),
            Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
              Flexible(child: Text(branchTitle, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800))),
              const SizedBox(width: 10),
              Text(c.t.done2('$done', '${items.length}'), style: TextStyle(color: p.sub, fontSize: 13)),
            ]),
          ]);
          final filters = [
            const SizedBox(width: 8),
            SizedBox(
              width: 170,
              child: Choice<String>(label: c.t.memberLabel, value: c.memberFilter, items: c.memberChoices, onChanged: c.setMemberFilter),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 170,
              child: Choice<String>(
                label: c.t.priority,
                value: c.filter,
                items: {'all': c.t.allPriorities, for (final i in [2, 1, 0]) '$i': c.t.priority2(c.priorityNames[i])},
                onChanged: c.setFilter,
              ),
            ),
          ];
          final add = Soft(c.t.newTask, () => openEditor(context, c), icon: Icons.add, primary: true);
          // Without room for everything in one row, the filters get their own.
          if (box.maxWidth < 940) {
            return Column(children: [
              Row(children: [Expanded(child: title), const SizedBox(width: 8), add]),
              const SizedBox(height: 12),
              Row(children: [Expanded(child: _SearchBox(c)), ...filters]),
            ]);
          }
          return Row(children: [
            Expanded(child: title),
            const SizedBox(width: 8),
            SizedBox(width: 200, child: _SearchBox(c)),
            ...filters,
            const SizedBox(width: 8),
            add,
          ]);
        }),
      ),
      Expanded(
        child: switch (c.mode) {
          ViewMode.board => BoardView(c),
          ViewMode.calendar => CalendarView(c),
          ViewMode.graph => GraphView(c),
          ViewMode.heat => HeatView(c),
        },
      ),
    ]);
  }
}

/// Offers the computer's language once, before the user has chosen one.
class _LanguageSuggestion extends StatelessWidget {
  const _LanguageSuggestion(this.c, this.offer);
  final WorkspaceController c;
  final LanguageOffer offer;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      right: 24,
      bottom: 24,
      child: Material(
        color: context.pal.card,
        borderRadius: BorderRadius.circular(12),
        elevation: 6,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Text(c.t.languageAvailable(offer.name)),
            const SizedBox(width: 14),
            Soft(c.t.useLanguage(offer.name), () => chooseLanguage(c, offer), primary: true),
            const SizedBox(width: 6),
            Soft(c.t.notNow, () => _guard(c, c.lang.closeSuggestion)),
          ]),
        ),
      ),
    );
  }
}

class _SearchBox extends StatefulWidget {
  const _SearchBox(this.c);
  final WorkspaceController c;
  @override
  State<_SearchBox> createState() => _SearchBoxState();
}

class _SearchBoxState extends State<_SearchBox> {
  final ctrl = TextEditingController();

  @override
  void dispose() {
    ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // The query is cleared when another story or branch is chosen.
    if (ctrl.text != widget.c.query) ctrl.text = widget.c.query;
    return TextField(
      controller: ctrl,
      onChanged: widget.c.setQuery,
      decoration: fieldDecoration(hintText: widget.c.t.searchTasks, prefixIcon: Icon(Icons.search, size: 18)),
    );
  }
}

Future<void> _guard(WorkspaceController c, Future<void> Function() action) async {
  try {
    await action();
  } on AppError catch (e) {
    c.toastError(e);
  }
}
