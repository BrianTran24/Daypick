import 'package:flutter/material.dart';

import '../app_controller.dart';
import '../model.dart';
import 'editor.dart';
import 'theme.dart';
import 'widgets.dart';

/// One task card. Used on the board and in the heatmap results.
class TaskCard extends StatelessWidget {
  const TaskCard(this.item, this.c, {super.key});
  final Item item;
  final AppController c;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final t = item.task;
    final done = t['status'] == 2;
    final today = day();
    final dayText = t['day'] as String;
    final late = !done && dayText.isNotEmpty && dayText.compareTo(today) < 0;
    final tags = ((t['tags'] as List?) ?? []).cast<Json>();
    final extra = (t['additionalAssignees'] as List?)?.length ?? 0;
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
                  onTap: () => _run(c, () => c.move(item, done ? 0 : 2)),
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
                  child: Text('${t['title']}',
                      style: TextStyle(fontWeight: FontWeight.w700, decoration: done ? TextDecoration.lineThrough : null)),
                ),
                Tooltip(
                  message: '${priorityNames[t['priority'] as int]} priority',
                  child: Icon(Icons.flag, size: 16, color: p.priority(t['priority'] as int)),
                ),
              ]),
              if ((t['notes'] as String).isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text('${t['notes']}', maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: p.sub, fontSize: 13)),
                ),
              if (tags.isNotEmpty || item.branch['id'] != 'main')
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Wrap(spacing: 5, runSpacing: 5, children: [
                    for (final tag in tags) TagChip(tag),
                    if (item.branch['id'] != 'main')
                      Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.account_tree, size: 12, color: p.sub),
                        const SizedBox(width: 3),
                        Text('${item.branch['name']}', style: TextStyle(fontSize: 11, color: p.sub)),
                      ]),
                  ]),
                ),
              const SizedBox(height: 8),
              Row(children: [
                Icon(Icons.schedule, size: 14, color: late ? p.red : p.sub),
                const SizedBox(width: 4),
                Text(
                  dayText.isEmpty
                      ? 'No deadline'
                      : '${dayText == today ? 'Today' : dayText.substring(5).replaceFirst('-', '/')} ${timeText(t['due'] as int)}',
                  style: TextStyle(fontSize: 12, color: late ? p.red : p.sub),
                ),
                const Spacer(),
                if (t['assignee'] != null)
                  Text('${c.who(t['assignee'] as Json)}${extra > 0 ? ' +$extra' : ''}', style: TextStyle(fontSize: 12, color: p.sub)),
              ]),
            ]),
          ),
        ),
      ),
    );
  }
}

Future<void> _run(AppController c, Future<void> Function() fn) async {
  if (c.busy > 0) return;
  try {
    await fn();
  } on AppError catch (e) {
    c.toast(e.message);
  }
}

class BoardView extends StatelessWidget {
  const BoardView(this.c, {super.key});
  final AppController c;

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
              child: _Column(c, col, shown.where((x) => x.task['status'] == col['id']).toList(), p),
            ),
          ),
      ]),
    );
  }
}

class _Column extends StatelessWidget {
  const _Column(this.c, this.col, this.cards, this.p);
  final AppController c;
  final Json col;
  final List<Item> cards;
  final Palette p;

  @override
  Widget build(BuildContext context) {
    final id = col['id'] as int;
    return DragTarget<Item>(
      onWillAcceptWithDetails: (d) => d.data.task['status'] != id,
      onAcceptWithDetails: (d) => _run(c, () => c.move(d.data, id)),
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
            Text('${col['name']}', style: const TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(width: 6),
            Text('${cards.length}', style: TextStyle(color: p.sub)),
            const Spacer(),
            IconBtn(Icons.add, 'Add task', () => openEditor(context, c, status: id)),
          ]),
          const SizedBox(height: 6),
          Expanded(
            child: ListView(children: [
              for (final x in cards)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Draggable<Item>(
                    data: x,
                    feedback: SizedBox(width: 280, child: Opacity(opacity: 0.9, child: TaskCard(x, c))),
                    childWhenDragging: Opacity(opacity: 0.35, child: TaskCard(x, c)),
                    child: TaskCard(x, c),
                  ),
                ),
              Soft('Add task', () => openEditor(context, c, status: id), icon: Icons.add),
            ]),
          ),
        ]),
      ),
    );
  }
}
