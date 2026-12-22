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

    final u = await buildDependencies(store: MemoryStore(), github: FakeGitHub({}));
    final c = WorkspaceController(u);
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

    final u = await buildDependencies(store: MemoryStore(), github: FakeGitHub({}));
    final c = WorkspaceController(u);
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
}
