import 'package:flutter/material.dart';

import '../../core/dates.dart';
import '../controllers/workspace_controller.dart';
import '../dialogs/task_editor.dart';
import '../theme/palette.dart';
import '../widgets/common.dart';
import 'view_parts.dart';

const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
/// A month of deadlines. Weeks start on Monday.
class CalendarView extends StatelessWidget {
  const CalendarView(this.c, {super.key});
  final WorkspaceController c;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final m = c.month;
    final first = DateTime(m.year, m.month, 1);
    // Weeks start on Monday.
    final start = first.subtract(Duration(days: (first.weekday + 6) % 7));
    final shown = c.visibleItems;
    final today = day();
    return Surface(
      child: Column(children: [
        Row(children: [
          Text('${_months[m.month - 1]} ${m.year}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const Spacer(),
          IconBtn(Icons.chevron_left, 'Previous month', () => c.setMonth(DateTime(m.year, m.month - 1, 1))),
          Soft('Today', () => c.setMonth(DateTime.now())),
          IconBtn(Icons.chevron_right, 'Next month', () => c.setMonth(DateTime(m.year, m.month + 1, 1))),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          for (final w in _weekdays)
            Expanded(child: Center(child: Text(w, style: TextStyle(color: p.sub, fontWeight: FontWeight.w600)))),
        ]),
        const SizedBox(height: 4),
        Expanded(
          child: Column(children: [
            for (var week = 0; week < 6; week++)
              Expanded(
                child: Row(children: [
                  for (var d = 0; d < 7; d++)
                    Expanded(child: _cell(context, start.add(Duration(days: week * 7 + d)), m, shown, today, p)),
                ]),
              ),
          ]),
        ),
      ]),
    );
  }

  Widget _cell(BuildContext context, DateTime date, DateTime month, List<TaskItem> shown, String today, Palette p) {
    final key = dateKey(date);
    final inMonth = date.month == month.month;
    final tasks = shown.where((x) => x.task.day == key).toList();
    return Container(
      margin: const EdgeInsets.all(2),
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: key == today ? p.on : null,
        border: Border.all(color: p.line),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Opacity(
        opacity: inMonth ? 1 : 0.4,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          InkWell(
            onTap: () => openEditor(context, c, date: key),
            child: Text('${date.day}', style: TextStyle(fontWeight: FontWeight.w700, color: key == today ? p.orange : p.fg)),
          ),
          Expanded(
            child: ListView(children: [for (final x in tasks) MiniTask(x, c)]),
          ),
        ]),
      ),
    );
  }
}
