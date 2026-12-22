import 'package:daypick/app/dependencies.dart';
import 'package:daypick/domain/entities/notice.dart';
import 'package:daypick/presentation/pages/daypick_app.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import 'app_smoke_test.dart' show ignoreOverflow;

Notice notice(int id, String who) => Notice(
      id: id,
      source: 'zentao',
      parts: [NoticePart(who, strong: true), const NoticePart(' assigned Bug #1 to you')],
      unread: true,
      time: DateTime(2026, 12, 22, 9),
      link: Uri.parse('https://zentao.test/bug-view-$id.html'),
    );

void main() {
  late FakeNotificationServer server;
  late FakeLinks links;

  Future<void> start(WidgetTester tester) async {
    ignoreOverflow();
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    server = FakeNotificationServer();
    links = FakeLinks();
    final u = await buildDependencies(store: MemoryStore(), github: FakeGitHub({}), backupFiles: NoBackupFiles());
    final c = await workspace(u, await languages(), server: server, links: links);
    addTearDown(c.dispose);
    addTearDown(c.notices.dispose);
    await tester.pumpWidget(DaypickApp(c));
    c.notices.start();
    await tester.pumpAndSettle();
  }

  Future<void> press(WidgetTester tester, String text) async {
    await tester.tap(find.text(text).last);
    await tester.pumpAndSettle();
  }

  Future<void> connect(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Notifications'));
    await tester.pumpAndSettle();
    await press(tester, 'Connect to server');
    await tester.enterText(find.byType(TextField).last, 'let-me-in');
    await press(tester, 'Connect');
  }

  testWidgets('a wrong code keeps the form open', (tester) async {
    await start(tester);
    await tester.tap(find.byTooltip('Notifications'));
    await tester.pumpAndSettle();
    await press(tester, 'Connect to server');
    await tester.enterText(find.byType(TextField).last, 'guess');
    await press(tester, 'Connect');
    expect(find.textContaining('access code isn’t valid'), findsOneWidget);
    expect(find.text('Access code'), findsWidgets);
  });

  testWidgets('sets up a source, links an account and shows what arrives', (tester) async {
    await start(tester);
    await connect(tester);
    expect(find.text('Not connected'), findsNWidgets(2));

    // The administrator connects ZenTao over plain http, so is warned once.
    await press(tester, 'ZenTao');
    await press(tester, 'Set up');
    final fields = find.byType(TextField);
    final first = fields.evaluate().length - 4;
    await tester.enterText(fields.at(first), 'http://zentao.test');
    await tester.enterText(fields.at(first + 1), 'bot');
    await tester.enterText(fields.at(first + 2), 'right');
    await press(tester, 'Continue');
    expect(find.textContaining('This address uses http'), findsOneWidget);
    await press(tester, 'Continue');
    await press(tester, 'Save and connect');
    expect(find.text('Choose at least one.'), findsOneWidget);
    await press(tester, 'Product B');
    await press(tester, 'Save and connect');
    expect(server.setups[SourceKind.zentao]!.watch.single.id, '2');

    await press(tester, 'ZenTao');
    await press(tester, 'Link my account');
    await tester.enterText(find.byType(TextField).at(find.byType(TextField).evaluate().length - 2), 'an');
    await tester.enterText(find.byType(TextField).last, 'pw');
    await press(tester, 'Link my account');
    expect(find.text('Linked as an'), findsOneWidget);
    await tester.tap(find.byTooltip('Close').last);
    await tester.pumpAndSettle();

    server.add(notice(1, 'Binh'));
    server.add(notice(2, 'Chi'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Notifications, 2 unread'), findsOneWidget);
    expect(find.textContaining('assigned Bug #1', findRichText: true), findsNWidgets(2));

    // Opening one goes to the original and marks it read.
    await tester.tap(find.textContaining('Chi assigned', findRichText: true));
    await tester.pumpAndSettle();
    expect(links.opened.single.path, '/bug-view-2.html');
    expect(find.byTooltip('Notifications, 1 unread'), findsOneWidget);

    await press(tester, 'Unread');
    expect(find.textContaining('assigned Bug #1', findRichText: true), findsOneWidget);
    await tester.tap(find.byTooltip('Mark all as read'));
    await tester.pumpAndSettle();
    expect(find.text('Nothing unread'), findsOneWidget);
    expect(find.byTooltip('Notifications'), findsOneWidget);
  });

  testWidgets('reconnects after losing the server', (tester) async {
    await start(tester);
    await connect(tester);
    await tester.tap(find.byTooltip('Close').last);
    await tester.pumpAndSettle();
    server.drop();
    await tester.pumpAndSettle();
    expect(find.textContaining('Trying again'), findsOneWidget);
    server.offline = false;
    server.notices.add(notice(1, 'Binh'));
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.textContaining('Trying again'), findsNothing);
    expect(find.byTooltip('Notifications, 1 unread'), findsOneWidget);
  });

  testWidgets('someone who is not an administrator cannot set up sources', (tester) async {
    await start(tester);
    server.admin = false;
    await connect(tester);
    await press(tester, 'Discord');
    expect(find.textContaining('Ask an administrator'), findsOneWidget);
    expect(find.text('Set up'), findsNothing);
  });
}
