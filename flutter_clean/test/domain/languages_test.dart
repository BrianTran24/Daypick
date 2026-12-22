import 'package:daypick/core/errors.dart';
import 'package:daypick/domain/entities/language.dart';
import 'package:daypick/domain/usecases/languages/languages.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

void main() {
  late MemoryLanguageStore store;
  late FakeTms tms;

  setUp(() {
    store = MemoryLanguageStore();
    tms = FakeTms()
      ..release = 3
      ..texts = {
        'en': {'board': 'Board!'},
        'vi': {'board': 'Bảng', 'connected': 'Đã kết nối {count}'},
      };
  });

  Future<Languages> open({int bundled = 3}) => Languages.open(store, tms, bundledRelease: bundled);

  test('only the chosen language is downloaded, and only for a new release', () async {
    final l = await open();
    await l.check();
    expect(tms.downloads, isEmpty);
    expect(l.current, 'en');

    await l.choose('vi');
    expect(l.current, 'vi');
    await l.check();
    expect(tms.downloads, ['vi#3']);

    tms.release = 4;
    await l.check();
    expect(tms.downloads, ['vi#3', 'en#4', 'vi#4']);
    expect(l.release, 4);
  });

  test('works offline with what is on the computer', () async {
    await (await open()).choose('vi');
    tms.offline = true;
    final l = await open();
    expect(l.current, 'vi');
    await expectLater(l.check(), throwsA(isA<AppError>()));
    expect(l.pack!.texts['board'], 'Bảng');
    await l.choose('en');
    expect(l.current, 'en');
    await l.choose('vi');
    expect(l.current, 'vi');
  });

  test('a failed download changes nothing', () async {
    final l = await open();
    await l.check();
    tms.offline = true;
    await expectLater(l.choose('vi'), throwsA(isA<AppError>()));
    expect(store.settings.chosen, isNull);
    expect(l.current, 'en');
  });

  test('an older release is refused', () async {
    final l = await open();
    await l.choose('vi');
    tms
      ..release = 2
      ..texts['vi'] = {'board': 'Cũ'};
    await l.check();
    expect(l.pack!.texts['board'], 'Bảng');
    expect(store.settings.release, 3);
  });

  test('downloaded English is used only when newer than the built-in text', () async {
    final l = await open(bundled: 2);
    await l.check();
    expect(l.english!.texts['board'], 'Board!');
    expect((await open(bundled: 3)).english, isNull);
  });

  test('texts fall back to English and wrong placeholders are ignored', () async {
    tms.texts['vi'] = {'board': 'Bảng', 'connected': 'Đã kết nối', 'synced': '“{name}” đã đồng bộ', 'low': ' ', 'unknown': 'x'};
    final c = await languages(store: store, tms: tms);
    await c.choose('vi');
    expect(c.text.board, 'Bảng');
    expect(c.text.connected('2'), '2 connected');
    expect(c.text.synced('{name}'), '“{name}” đã đồng bộ');
    expect(c.text.low, 'Low');
  });

  test('the computer’s language is suggested until the user decides', () async {
    final c = await languages(store: store, tms: tms, system: const Locale('vi', 'VN'));
    expect(c.suggestion, isNull);
    await c.check();
    expect(c.suggestion!.code, 'vi');
    await c.closeSuggestion();
    expect(c.suggestion, isNull);

    final other = await languages(tms: tms, system: const Locale('en', 'US'));
    await other.check();
    expect(other.suggestion, isNull);
  });

  test('language codes are safe file names', () {
    expect(['vi', 'pt_BR', 'zh_Hans'].every(isLanguageCode), isTrue);
    expect(['', '../x', 'VI', 'vi/..', null].any(isLanguageCode), isFalse);
  });
}
