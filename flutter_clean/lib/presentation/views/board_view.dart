import 'package:flutter/material.dart';

import '../controllers/workspace_controller.dart';
import '../dialogs/task_editor.dart';
import '../theme/palette.dart';
import '../widgets/common.dart';
import 'task_card.dart';

/// The board: one column per list, with drag and drop between lists.
class BoardView extends StatelessWidget {
  const BoardView(this.c, {super.key});
  final WorkspaceController c;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final shown = c.visibleItems;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 6, 24, 20),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (final col in c.columns)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: _Column(c, col, shown.where((x) => x.task.status == col.id).toList(), p),
            ),
          ),
      ]),
    );
  }
}

class _Column extends StatelessWidget {
  const _Column(this.c, this.col, this.cards, this.p);
  final WorkspaceController c;
  final ColumnView col;
  final List<TaskItem> cards;
  final Palette p;

  @override
  Widget build(BuildContext context) {
    final id = col.id;
    return DragTarget<TaskItem>(
      onWillAcceptWithDetails: (d) => d.data.task.status != id,
      onAcceptWithDetails: (d) => runTaskAction(c, () => c.move(d.data, id)),
      builder: (context, hovering, _) => Container(
        decoration: BoxDecoration(
          color: p.col,
          borderRadius: BorderRadius.circular(14),
          border: hovering.isNotEmpty ? Border.all(color: p.brand, width: 2) : null,
        ),
        padding: const EdgeInsets.all(10),
        child: Column(children: [
          Row(children: [
            Dot(p.status(id), size: 9),
            const SizedBox(width: 8),
            Text(col.name, style: const TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(width: 6),
            Text('${cards.length}', style: TextStyle(color: p.sub)),
            const Spacer(),
            IconBtn(Icons.add, c.t.addTask, () => openEditor(context, c, status: id)),
          ]),
          const SizedBox(height: 6),
          Expanded(
            child: ListView(children: [
              for (final x in cards)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Draggable<TaskItem>(
                    data: x,
                    feedback: SizedBox(width: 280, child: Opacity(opacity: 0.9, child: TaskCard(x, c))),
                    childWhenDragging: Opacity(opacity: 0.35, child: TaskCard(x, c)),
                    child: TaskCard(x, c),
                  ),
                ),
              Soft(c.t.addTask, () => openEditor(context, c, status: id), icon: Icons.add),
            ]),
          ),
        ]),
      ),
    );
  }
}
