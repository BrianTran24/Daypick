import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:daypick/model.dart';
import 'package:daypick/sync.dart' as sync;
import 'package:flutter_test/flutter_test.dart';

void main() {
  // Key derivation uses 600,000 rounds, so these tests are slow in pure Dart.
  const slow = Timeout(Duration(minutes: 3));

  test('opens the Mac encrypted legacy backup and rejects tampering', () async {
    final files = Directory('../tests/Fixtures');
    final bytes = Uint8List.fromList(base64.decode((await File('${files.path}/legacy-backup.base64').readAsString()).replaceAll(RegExp(r'\s'), '')));
    // The fixture was encrypted with this exact passphrase (e + combining accent), so it must stay unchanged.
    // Only an NFC-normalizing implementation can open it with the precomposed form too.
    final rows = await sync.open(bytes, '备份测试密钥-e\u0301-daypick');
    final expected = jsonDecode(await File('${files.path}/legacy-workspace.json').readAsString())['repos'];
    expect(same(validate(rows), normalizeNumbers(expected)), isTrue);

    final bad = Uint8List.fromList(bytes)..[50] ^= 1;
    await expectLater(sync.open(bad, '备份测试密钥-é-daypick'), throwsA(isA<AppError>()));
    await expectLater(sync.seal(rows, 'tiny'), throwsA(isA<AppError>()));
  }, timeout: slow);

  test('seal and open round trip', () async {
    final l = line('Round trip');
    final bytes = await sync.seal([l], 'a long enough passphrase');
    expect(utf8.decode(bytes.sublist(0, 4)), 'DPK1');
    final back = await sync.open(bytes, 'a long enough passphrase') as List;
    expect(same(back, [l]), isTrue);
    await expectLater(sync.open(bytes, 'another long passphrase'), throwsA(isA<AppError>()));
  }, timeout: slow);

  test('signature rules', () {
    expect(sync.signatureOK('Alex'), isTrue);
    expect(sync.signatureOK(' Alex'), isFalse);
    expect(sync.signatureOK('a' * 41), isFalse);
    expect(sync.signatureOK('x\u202Ey'), isFalse);
  });
}
