import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tool/l10n.dart';

void main() {
  test('downloaded_localizations.dart matches app_en.arb', () {
    String read(String path) => File(path).readAsStringSync().replaceAll('\r\n', '\n');
    expect(read(outPath) == generate(read(arbPath)), isTrue, reason: 'Run: dart run tool/l10n.dart');
  });
}
