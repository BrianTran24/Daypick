// Calendar, branch timeline and heatmap views. Port of draw() in client.js.
import 'package:flutter/material.dart';

import '../app_controller.dart';
import '../model.dart';
import 'board.dart';
import 'editor.dart';
import 'theme.dart';
import 'widgets.dart';

const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

class _Surface extends StatelessWidget {
  const _Surface({required this.child});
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

class _MiniTask extends StatelessWidget {
  const _MiniTask(this.item, this.c, {this.prefix = ''});
  final Item item;
  final AppController c;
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
          Dot(p.priority(item.task['priority'] as int), size: 7),
          const SizedBox(width: 5),
          Expanded(child: Text('$prefix${item.task['title']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12))),
        ]),
      ),
    );
  }
}

class CalendarView extends StatelessWidget {
  const CalendarView(this.c, {super.key});
  final AppController c;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final m = c.month;
    final first = DateTime(m.year, m.month, 1);
    // Weeks start on Monday.
    final start = first.subtract(Duration(days: (first.weekday + 6) % 7));
    final shown = c.visibleItems;
    final today = day();
    return _Surface(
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

  Widget _cell(BuildContext context, DateTime date, DateTime month, List<Item> shown, String today, Palette p) {
    final key = dateKey(date);
    final inMonth = date.month == month.month;
    final tasks = shown.where((x) => x.task['day'] == key).toList();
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
            child: ListView(children: [for (final x in tasks) _MiniTask(x, c)]),
          ),
        ]),
      ),
    );
  }
}

class GraphView extends StatelessWidget {
  const GraphView(this.c, {super.key});
  final AppController c;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final shown = c.visibleItems;
    final dates = <String>{
      for (final x in shown) ...[
        if (x.task['createdAt'] != null) dateKey(DateTime.fromMillisecondsSinceEpoch(x.task['createdAt'] as int)),
        x.task['day'] as String,
      ]
    }..remove('');
    final sorted = dates.toList()..sort();
    final rows = c.branches.where((b) => c.branch == 'main' || b['id'] == c.branch).toList();
    const label = 150.0, cell = 168.0;
    return _Surface(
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
                          Dot(p.branch((b['colorSlot'] as int?) ?? 0), size: 9),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(b['id'] == 'main' ? c.lineTitle(c.current) : '${b['name']}',
                                maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
                          ),
                        ]),
                      ),
                      for (final d in sorted)
                        SizedBox(
                          width: cell,
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            for (final x in shown.where((x) =>
                                identical(x.branch, b) &&
                                (x.task['day'] == d ||
                                    (x.task['createdAt'] != null &&
                                        dateKey(DateTime.fromMillisecondsSinceEpoch(x.task['createdAt'] as int)) == d))))
                              _MiniTask(x, c, prefix: x.task['day'] == d ? 'Due · ' : 'Created · '),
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

class HeatView extends StatelessWidget {
  const HeatView(this.c, {super.key});
  final AppController c;

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final shown = c.visibleItems;
    final counts = <String, int>{};
    for (final x in shown) {
      final d = x.task['day'] as String;
      if (d.isNotEmpty) counts[d] = (counts[d] ?? 0) + 1;
    }
    final n = DateTime.now();
    final start = DateTime(n.year, n.month, n.day - 363);
    final cells = [for (var i = 0; i < 364; i++) DateTime(start.year, start.month, start.day + i)];
    final heat = Palette.heat;
    final dayTasks = shown.where((x) => x.task['day'] == c.focusDate).toList();
    return _Surface(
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
