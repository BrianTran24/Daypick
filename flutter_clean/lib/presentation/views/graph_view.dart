import 'package:flutter/material.dart';

import '../../core/dates.dart';
import '../controllers/workspace_controller.dart';
import '../theme/palette.dart';
import '../widgets/common.dart';
import 'view_parts.dart';

/// Each branch's tasks by the day they were created and the day they are due.
class GraphView extends StatelessWidget {
  const GraphView(this.c, {super.key});
  final WorkspaceController c;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final shown = c.visibleItems;
    final dates = <String>{
      for (final x in shown) ...[
        if (x.task.createdAt != null) dateKey(DateTime.fromMillisecondsSinceEpoch(x.task.createdAt!)),
        x.task.day,
      ]
    }..remove('');
    final sorted = dates.toList()..sort();
    final rows = c.branches.where((b) => c.branch == 'main' || b.id == c.branch).toList();
    const label = 150.0, cell = 168.0;
    return Surface(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Branch timeline', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        const SizedBox(height: 10),
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: label + cell * (sorted.isEmpty ? 1 : sorted.length),
              child: ListView(children: [
                Row(children: [
                  const SizedBox(width: label, child: Text('Branch', style: TextStyle(fontWeight: FontWeight.w700))),
                  for (final d in sorted) SizedBox(width: cell, child: Text(d, style: TextStyle(color: p.sub, fontWeight: FontWeight.w600))),
                ]),
                const SizedBox(height: 8),
                for (final b in rows)
                  Container(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    decoration: BoxDecoration(border: Border(top: BorderSide(color: p.line))),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      SizedBox(
                        width: label,
                        child: Row(children: [
                          Dot(p.branch(b.colorSlot ?? 0), size: 9),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(b.isMain ? c.lineTitle(c.current) : b.name,
                                maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
                          ),
                        ]),
                      ),
                      for (final d in sorted)
                        SizedBox(
                          width: cell,
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            for (final x in shown.where((x) =>
                                x.branch.id == b.id &&
                                (x.task.day == d ||
                                    (x.task.createdAt != null &&
                                        dateKey(DateTime.fromMillisecondsSinceEpoch(x.task.createdAt!)) == d))))
                              MiniTask(x, c, prefix: x.task.day == d ? 'Due · ' : 'Created · '),
                          ]),
                        ),
                    ]),
                  ),
              ]),
            ),
          ),
        ),
      ]),
    );
  }
}
