import 'package:daypick/app/dependencies.dart';
import 'package:daypick/core/json.dart';
import 'package:daypick/domain/rules/seed.dart';
import 'package:daypick/presentation/controllers/workspace_controller.dart';
import 'package:daypick/presentation/pages/daypick_app.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import 'app_smoke_test.dart' show ignoreOverflow;

const alex = {'id': 7, 'login': 'alex'}, sam = {'id': 8, 'login': 'sam'};

/// The starting workspace with two tasks assigned: one to alex and sam, one to sam.
Json assigned() {
  final w = seedWorkspace();
  final tasks = <Json>[];
  void collect(dynamic x) {
    if (x is Map) {
      if (x['title'] is String && x['priority'] is int) tasks.add(x as Json);
      x.values.forEach(collect);
    } else if (x is List) {
      x.forEach(collect);
    }
  }

  collect(w['lines']);
  for (final t in tasks) {
    if (t['title'] == 'Open Daypick') t.addAll({'assignee': alex, 'additionalAssignees': [sam]});
    if (t['title'] == 'Drag a card to another list') t['assignee'] = sam;
  }
  return w;
}

void main() {
  Future<WorkspaceController> start(WidgetTester tester, Size size) async {
    ignoreOverflow();
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final u = await buildDependencies(store: MemoryStore(assigned()), github: FakeGitHub({}), backupFiles: NoBackupFiles());
    final c = await workspace(u, await languages());
    addTearDown(c.dispose);
    await tester.pumpWidget(DaypickApp(c));
    await tester.pumpAndSettle();
    return c;
  }

  Future<void> choose(WidgetTester tester, String to) async {
    await tester.tap(find.byType(DropdownButton<String>).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text(to).last);
    await tester.pumpAndSettle();
  }

  List<String> shown(WorkspaceController c) => [for (final x in c.visibleItems) x.task.title]..sort();

  testWidgets('filters by any assignee, and by none', (tester) async {
    final c = await start(tester, const Size(1600, 1000));
    expect(c.memberChoices.values, ['All members', 'Unassigned', '@alex', '@sam']);

    await choose(tester, '@sam');
    expect(shown(c), ['Drag a card to another list', 'Open Daypick']);
    expect(find.text('Add tags to today’s task'), findsNothing);

    await choose(tester, '@alex');
    expect(shown(c), ['Open Daypick']);

    // It combines with the priority filter.
    c.setFilter('${c.visibleItems.single.task.priority == 0 ? 1 : 0}');
    expect(shown(c), isEmpty);
    c.setFilter('all');

    c.setMemberFilter('none');
    expect(shown(c), hasLength(3));
    expect(shown(c), isNot(contains('Open Daypick')));

    c.showBranch(c.current.main.id);
    expect(c.memberFilter, 'all');
  });

  testWidgets('returns to everyone when the person has no task left', (tester) async {
    final c = await start(tester, const Size(1600, 1000));
    c.setMemberFilter('7');
    await tester.pumpAndSettle();
    await c.deleteTask(c.visibleItems.single);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(c.memberFilter, 'all');
    expect(shown(c), hasLength(4));
  });

  testWidgets('sits between the search box and the priority filter at every width', (tester) async {
    for (final width in [1700.0, 1280.0, 1000.0]) {
      await start(tester, Size(width, 800));
      final search = tester.getRect(find.widgetWithIcon(TextField, Icons.search));
      final member = tester.getRect(find.text('All members').last);
      final priority = tester.getRect(find.text('All priorities').last);
      expect(search.right < member.left && member.right < priority.left, isTrue, reason: '$width');
      expect((search.center.dy - priority.center.dy).abs() < 12, isTrue, reason: '$width');
    }
  });
}
