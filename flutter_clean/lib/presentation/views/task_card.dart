import 'package:flutter/material.dart';

import '../../core/dates.dart';
import '../../core/errors.dart';
import '../controllers/workspace_controller.dart';
import '../dialogs/task_editor.dart';
import '../theme/palette.dart';
import '../widgets/common.dart';

/// Runs a task action unless the window is busy, and shows its error as a toast.
Future<void> runTaskAction(WorkspaceController c, Future<void> Function() fn) async {
  if (c.busy > 0) return;
  try {
    await fn();
  } on AppError catch (e) {
    c.toastError(e);
  }
}

/// One task card. Used on the board and in the heatmap results.
class TaskCard extends StatelessWidget {
  const TaskCard(this.item, this.c, {super.key});
  final TaskItem item;
  final WorkspaceController c;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final t = item.task;
    final done = t.done;
    final today = day();
    final dayText = t.day;
    final late = !done && dayText.isNotEmpty && dayText.compareTo(today) < 0;
    final tags = t.tags;
    final extra = t.additionalAssignees.length;
    return Material(
      color: p.card,
      borderRadius: BorderRadius.circular(12),
      elevation: 0.5,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => openEditor(context, c, item: item),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Opacity(
            opacity: done ? 0.62 : 1,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                InkWell(
                  onTap: () => runTaskAction(c, () => c.move(item, done ? 0 : 2)),
                  customBorder: const CircleBorder(),
                  child: Container(
                    width: 20,
                    height: 20,
                    margin: const EdgeInsets.only(right: 8, top: 1),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: done ? p.green : null,
                      border: Border.all(color: done ? p.green : p.sub, width: 1.5),
                    ),
                    child: done ? const Icon(Icons.check, size: 13, color: Colors.white) : null,
                  ),
                ),
                Expanded(
                  child: Text(t.title, style: TextStyle(fontWeight: FontWeight.w700, decoration: done ? TextDecoration.lineThrough : null)),
                ),
                Tooltip(
                  message: c.t.priority2(c.priorityNames[t.priority]),
                  child: Icon(Icons.flag, size: 16, color: p.priority(t.priority)),
                ),
              ]),
              if (t.notes.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(t.notes, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: p.sub, fontSize: 13)),
                ),
              if (tags.isNotEmpty || !item.branch.isMain)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Wrap(spacing: 5, runSpacing: 5, children: [
                    for (final tag in tags) TagChip(tag),
                    if (!item.branch.isMain)
                      Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.account_tree, size: 12, color: p.sub),
                        const SizedBox(width: 3),
                        Text(item.branch.name, style: TextStyle(fontSize: 11, color: p.sub)),
                      ]),
                  ]),
                ),
              const SizedBox(height: 8),
              Row(children: [
                Icon(Icons.schedule, size: 14, color: late ? p.red : p.sub),
                const SizedBox(width: 4),
                Text(
                  dayText.isEmpty
                      ? c.t.noDeadline
                      : '${dayText == today ? c.t.today : dayText.substring(5).replaceFirst('-', '/')} ${timeText(t.due)}',
                  style: TextStyle(fontSize: 12, color: late ? p.red : p.sub),
                ),
                const Spacer(),
                if (t.assignee != null)
                  Text('${c.who(t.assignee!)}${extra > 0 ? ' +$extra' : ''}', style: TextStyle(fontSize: 12, color: p.sub)),
              ]),
            ]),
          ),
        ),
      ),
    );
  }
}
