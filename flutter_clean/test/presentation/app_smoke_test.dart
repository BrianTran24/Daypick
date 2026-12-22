import 'package:daypick/app/dependencies.dart';
import 'package:daypick/presentation/controllers/workspace_controller.dart';
import 'package:daypick/presentation/pages/daypick_app.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

/// The test font is much wider than the system fonts, so tight rows overflow only in tests.
void ignoreOverflow() {
  final original = FlutterError.onError;
  FlutterError.onError = (details) {
    if (details.exceptionAsString().contains('overflowed')) return;
    original?.call(details);
  };
  addTearDown(() => FlutterError.onError = original);
}

void main() {
  testWidgets('every view renders the starting workspace', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final u = await buildDependencies(store: MemoryStore(), github: FakeGitHub({}), backupFiles: NoBackupFiles());
    final c = WorkspaceController(u, await languages());
    addTearDown(c.dispose);
    await tester.pumpWidget(DaypickApp(c));
    await tester.pumpAndSettle();

    expect(find.text('Quick Start'), findsWidgets);
    expect(find.text('Open Daypick'), findsOneWidget);
    expect(find.text('To Do'), findsOneWidget);

    for (final mode in [ViewMode.graph, ViewMode.heat, ViewMode.calendar, ViewMode.board]) {
      c.setMode(mode);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    // The branch shows only its own task.
    c.showBranch(c.branches[1].id);
    await tester.pumpAndSettle();
    expect(find.text('Join a team story from GitHub'), findsOneWidget);
    expect(find.text('Open Daypick'), findsNothing);
  });

  testWidgets('a task is created from the editor', (tester) async {
    ignoreOverflow();
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final u = await buildDependencies(store: MemoryStore(), github: FakeGitHub({}), backupFiles: NoBackupFiles());
    final c = WorkspaceController(u, await languages());
    addTearDown(c.dispose);
    await tester.pumpWidget(DaypickApp(c));
    await tester.pumpAndSettle();

    await tester.tap(find.text('New task').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Task name'), 'Write the report');
    await tester.tap(find.text('Create task'));
    await tester.pumpAndSettle();

    expect(find.text('Write the report'), findsOneWidget);
    expect(c.current.main.tasks.first.title, 'Write the report');
  });

  testWidgets('choosing a language downloads it and redraws the app', (tester) async {
    ignoreOverflow();
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final tms = FakeTms()
      ..release = 1
      ..texts = {
        'en': {'newTask': 'New task'},
        'vi': {'newTask': 'Việc mới', 'calendar': 'Lịch', 'language': 'Ngôn ngữ'},
      };
    final u = await buildDependencies(store: MemoryStore(), github: FakeGitHub({}), backupFiles: NoBackupFiles());
    final c = WorkspaceController(u, await languages(tms: tms, system: const Locale('vi', 'VN')));
    addTearDown(c.dispose);
    await tester.pumpWidget(DaypickApp(c));
    await tester.pumpAndSettle();
    expect(find.text('Daypick is available in Tiếng Việt.'), findsNothing);

    await c.lang.check();
    await tester.pumpAndSettle();
    expect(find.text('New task'), findsOneWidget);
    expect(find.text('Daypick is available in Tiếng Việt.'), findsOneWidget);

    await tester.tap(find.text('English'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Tiếng Việt'));
    await tester.pumpAndSettle();
    expect(find.text('Việc mới'), findsOneWidget);
    expect(find.text('Search tasks'), findsOneWidget); // not translated yet
    expect(find.text('Daypick is available in Tiếng Việt.'), findsNothing);

    c.setMode(ViewMode.calendar);
    c.setMonth(DateTime(2026, 3));
    await tester.pumpAndSettle();
    expect(find.text('Lịch'), findsWidgets);
    expect(find.text('Tháng 3 năm 2026'), findsOneWidget);

    // A new release shows without a restart.
    tms
      ..release = 2
      ..texts['vi']!['newTask'] = 'Thêm việc';
    await c.lang.check();
    await tester.pumpAndSettle();
    expect(find.text('Thêm việc'), findsOneWidget);
  });
}
