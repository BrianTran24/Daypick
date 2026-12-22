import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:daypick/core/errors.dart';
import 'package:daypick/data/languages/file_language_store.dart';
import 'package:daypick/data/languages/tms_language_source.dart';
import 'package:daypick/domain/entities/language.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('TmsLanguageSource', () {
    late SimpleKeyPair pair;
    late String signer;
    const file = '{"locale":"vi","release":2,"strings":{"save":"Lưu"}}\n';
    var served = file;

    Future<String> hash(String s) async =>
        (await Sha256().hash(utf8.encode(s))).bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

    Future<TmsLanguageSource> source({String project = 'daypick', bool tampered = false}) async {
      final payload = jsonEncode({
        'project': project,
        'release': 2,
        'languages': [
          {'code': 'vi', 'name': 'Tiếng Việt', 'sha256': await hash(file)},
          {'code': '../evil', 'name': 'x', 'sha256': ''},
        ],
      });
      final signature = await Ed25519().sign(utf8.encode(payload), keyPair: pair);
      final client = MockClient((r) async {
        if (r.url.path == '/api/v1/projects/daypick/latest') {
          return http.Response.bytes(
              utf8.encode(jsonEncode({'payload': tampered ? payload.replaceFirst('2', '9') : payload, 'signature': base64.encode(signature.bytes)})), 200);
        }
        if (r.url.path == '/api/v1/projects/daypick/releases/2/vi.json') return http.Response.bytes(utf8.encode(served), 200);
        return http.Response('', 404);
      });
      return TmsLanguageSource('http://tms.test/', 'daypick', [signer], client);
    }

    setUp(() async {
      served = file;
      pair = await Ed25519().newKeyPair();
      signer = base64.encode((await pair.extractPublicKey()).bytes);
    });

    test('downloads a signed release', () async {
      final s = await source();
      final r = (await s.latest())!;
      expect(r.number, 2);
      expect(r.languages.map((l) => l.code), ['vi']);
      final pack = await s.download(r, r.languages.single);
      expect(pack.texts, {'save': 'Lưu'});
    });

    test('refuses a changed manifest, another project and a changed file', () async {
      await expectLater((await source(tampered: true)).latest(), throwsA(isA<AppError>()));
      await expectLater((await source(project: 'other')).latest(), throwsA(isA<AppError>()));
      final s = await source();
      final r = (await s.latest())!;
      served = file.replaceFirst('Lưu', 'Xoá');
      await expectLater(s.download(r, r.languages.single), throwsA(isA<AppError>()));
    });

    test('refuses an unknown signer', () async {
      final s = await source();
      final stranger = base64.encode((await (await Ed25519().newKeyPair()).extractPublicKey()).bytes);
      final strict = TmsLanguageSource('http://tms.test', 'daypick', [stranger], MockClient((r) async => http.Response('{}', 200)));
      expect(await s.latest(), isNotNull);
      await expectLater(strict.latest(), throwsA(isA<AppError>()));
    });

    test('nothing published is not an error', () async {
      final s = TmsLanguageSource('http://tms.test', 'daypick', [signer], MockClient((r) async => http.Response('', 404)));
      expect(await s.latest(), isNull);
    });
  });

  test('FileLanguageStore keeps settings and packs and skips damaged files', () async {
    final root = await Directory.systemTemp.createTemp('daypick-languages');
    addTearDown(() => root.delete(recursive: true));
    final store = FileLanguageStore(Directory('${root.path}/languages'));
    expect((await store.loadSettings()).chosen, isNull);
    expect(await store.loadPacks(), isEmpty);

    await store.saveSettings(const LanguageSettings(chosen: 'vi', release: 4, offers: [LanguageOffer('vi', 'Tiếng Việt')], suggestionClosed: true));
    await store.savePack(const LanguagePack('vi', 4, {'save': 'Lưu'}));
    await File('${root.path}/languages/zh_Hans.json').writeAsString('{"locale":');

    final s = await store.loadSettings();
    expect((s.chosen, s.release, s.offers.single.name, s.suggestionClosed), ('vi', 4, 'Tiếng Việt', true));
    final packs = await store.loadPacks();
    expect(packs.single.texts, {'save': 'Lưu'});
  });
}
