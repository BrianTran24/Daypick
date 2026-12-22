import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:daypick/core/errors.dart';
import 'package:daypick/core/json.dart';
import 'package:daypick/data/crypto/dpk1_cipher.dart';
import 'package:daypick/domain/rules/signature.dart';
import 'package:daypick/domain/rules/story_rules.dart';
import 'package:daypick/domain/rules/validation.dart';
import 'package:flutter_test/flutter_test.dart' hide same;

void main() {
  // Key derivation uses 600,000 rounds, so these tests are slow in pure Dart.
  const slow = Timeout(Duration(minutes: 3));
  const cipher = Dpk1Cipher();

  test('opens the Mac encrypted legacy backup and rejects tampering', () async {
    final files = Directory('../tests/Fixtures');
    final bytes = Uint8List.fromList(
        base64.decode((await File('${files.path}/legacy-backup.base64').readAsString()).replaceAll(RegExp(r'\s'), '')));
    // The fixture was encrypted with this exact passphrase (e + combining accent), so it must stay unchanged.
    // Only an NFC-normalizing implementation can open it with the precomposed form too.
    final rows = await cipher.open(bytes, '备份测试密钥-e\u0301-daypick');
    final expected = jsonDecode(await File('${files.path}/legacy-workspace.json').readAsString())['repos'];
    expect(same(validate(rows), normalizeNumbers(expected)), isTrue);

    final bad = Uint8List.fromList(bytes)..[50] ^= 1;
    await expectLater(cipher.open(bad, '备份测试密钥-é-daypick'), throwsA(isA<AppError>()));
    await expectLater(cipher.seal(rows, 'tiny'), throwsA(isA<AppError>()));
  }, timeout: slow);

  test('seal and open round trip', () async {
    final l = newLine('Round trip');
    final bytes = await cipher.seal([l.json], 'a long enough passphrase');
    expect(utf8.decode(bytes.sublist(0, 4)), 'DPK1');
    final back = await cipher.open(bytes, 'a long enough passphrase') as List;
    expect(same(back, [l.json]), isTrue);
    await expectLater(cipher.open(bytes, 'another long passphrase'), throwsA(isA<AppError>()));
  }, timeout: slow);

  test('signature rules', () {
    expect(signatureOK('Alex'), isTrue);
    expect(signatureOK(' Alex'), isFalse);
    expect(signatureOK('a' * 41), isFalse);
    expect(signatureOK('x\u202Ey'), isFalse);
  });
}
