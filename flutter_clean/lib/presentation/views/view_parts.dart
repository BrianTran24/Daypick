// Pieces shared by the calendar, branch timeline and heatmap views.
import 'package:flutter/material.dart';

import '../controllers/workspace_controller.dart';
import '../dialogs/task_editor.dart';
import '../theme/palette.dart';
import '../widgets/common.dart';

/// The card-like surface the views are drawn on.
class Surface extends StatelessWidget {
  const Surface({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 6, 24, 20),
      child: Container(
        decoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(14), border: Border.all(color: p.line)),
        padding: const EdgeInsets.all(18),
        child: child,
      ),
    );
  }
}

class MiniTask extends StatelessWidget {
  const MiniTask(this.item, this.c, {super.key, this.prefix = ''});
  final TaskItem item;
  final WorkspaceController c;
  final String prefix;
  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: () => openEditor(context, c, item: item),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 3),
        child: Row(children: [
          Dot(p.priority(item.task.priority), size: 7),
          const SizedBox(width: 5),
          Expanded(child: Text('$prefix${item.task.title}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12))),
        ]),
      ),
    );
  }
}
