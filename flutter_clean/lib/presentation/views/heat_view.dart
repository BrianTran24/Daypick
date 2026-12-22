import 'package:flutter/material.dart';

import '../../core/dates.dart';
import '../controllers/workspace_controller.dart';
import '../dialogs/task_editor.dart';
import '../theme/palette.dart';
import '../widgets/common.dart';
import 'task_card.dart';
import 'view_parts.dart';

/// Deadlines over the last 52 weeks, and the tasks of the chosen day.
class HeatView extends StatelessWidget {
  const HeatView(this.c, {super.key});
  final WorkspaceController c;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final shown = c.visibleItems;
    final counts = <String, int>{};
    for (final x in shown) {
      final d = x.task.day;
      if (d.isNotEmpty) counts[d] = (counts[d] ?? 0) + 1;
    }
    final n = DateTime.now();
    final start = DateTime(n.year, n.month, n.day - 363);
    final cells = [for (var i = 0; i < 364; i++) DateTime(start.year, start.month, start.day + i)];
    const heat = Palette.heat;
    final dayTasks = shown.where((x) => x.task.day == c.focusDate).toList();
    return Surface(
      child: SingleChildScrollView(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Last 52 weeks · task deadlines', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 12),
          Wrap(spacing: 4, runSpacing: 4, children: [
            for (final d in cells)
              Builder(builder: (_) {
                final key = dateKey(d);
                final count = counts[key] ?? 0;
                return Tooltip(
                  message: '$key · $count ${count == 1 ? 'task' : 'tasks'}',
                  child: InkWell(
                    onTap: () => c.setFocus(key),
                    child: Container(
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                        color: count == 0 ? p.soft : heat[count.clamp(1, 4).toInt()],
                        borderRadius: BorderRadius.circular(3),
                        border: key == c.focusDate ? Border.all(color: p.brand, width: 2) : null,
                      ),
                    ),
                  ),
                );
              }),
          ]),
          const SizedBox(height: 18),
          Text(c.focusDate, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 10),
          if (dayTasks.isEmpty)
            Align(alignment: Alignment.centerLeft, child: Soft('Add a task for this day', () => openEditor(context, c, date: c.focusDate), icon: Icons.add))
          else
            Wrap(spacing: 10, runSpacing: 10, children: [for (final x in dayTasks) SizedBox(width: 300, child: TaskCard(x, c))]),
        ]),
      ),
    );
  }
}
