// Builds the app with the English text of the latest TMS release:
//
//   dart run tool/package.dart windows
//   dart run tool/package.dart macos --tms https://…
//
// It downloads the release, writes lib/l10n/app_en.arb and bundled_release.dart, builds, and tells
// the TMS which release this app version carries (when TMS_BUILD_TOKEN is set). It stops without
// changing anything when the release lacks a text the code uses.
import 'dart:convert';
import 'dart:io';

import 'package:daypick/core/config.dart';
import 'package:daypick/data/languages/tms_language_source.dart';
import 'package:daypick/domain/entities/language.dart';
import 'package:http/http.dart' as http;

import 'l10n.dart' as l10n;

Never fail(String message) {
  stderr.writeln(message);
  exit(1);
}

Future<void> main(List<String> args) async {
  if (args.isEmpty || args.first.startsWith('-')) fail('Usage: dart run tool/package.dart <windows|macos> [--tms <address>]');
  final at = args.indexOf('--tms');
  final url = at >= 0 && at + 1 < args.length ? args[at + 1] : tmsUrl;

  final source = TmsLanguageSource(url, tmsProject, tmsSigners);
  final LanguageRelease release;
  final LanguagePack english;
  try {
    release = await source.latest() ?? (fail('Nothing is published on $url yet.'));
    english = await source.download(release, release.languages.firstWhere((l) => l.code == builtInLanguage));
  } catch (_) {
    fail('Unable to download the latest release from $url. Check that the TMS runs and that its public key is in lib/core/config.dart.');
  }

  final arbFile = File(l10n.arbPath);
  final arb = jsonDecode(arbFile.readAsStringSync()) as Map<String, dynamic>;
  final keys = arb.keys.where((k) => !k.startsWith('@')).toList();
  final problems = <String>[];
  for (final k in keys) {
    final text = english.texts[k];
    if (text == null) {
      problems.add('$k: missing');
    } else if (l10n.placeholdersOf(text).toSet().difference(l10n.placeholdersOf('${arb[k]}').toSet()).isNotEmpty ||
        l10n.placeholdersOf('${arb[k]}').toSet().difference(l10n.placeholdersOf(text).toSet()).isNotEmpty) {
      problems.add('$k: placeholders differ');
    }
  }
  if (problems.isNotEmpty) {
    fail('Release #${release.number} doesn’t have every text this code uses:\n  ${problems.join('\n  ')}\n'
        'Send the English text to the TMS (tms import -source-only), publish a release, then try again.');
  }

  for (final k in keys) {
    arb[k] = english.texts[k];
  }
  _write(arbFile, '${const JsonEncoder.withIndent('  ').convert(arb)}\n');
  final bundled = File('lib/l10n/bundled_release.dart');
  _write(bundled, bundled.readAsStringSync().replaceFirst(RegExp(r'bundledRelease = \d+'), 'bundledRelease = ${release.number}'));
  l10n.main();
  stdout.writeln('English text: release #${release.number}');

  final build = await Process.start('flutter', ['build', args.first, '--release', '--dart-define=TMS_URL=$url'],
      runInShell: true, mode: ProcessStartMode.inheritStdio);
  if (await build.exitCode != 0) fail('The build failed.');

  final version = RegExp(r'^version:\s*(\S+)', multiLine: true).firstMatch(File('pubspec.yaml').readAsStringSync())!.group(1)!;
  final token = Platform.environment['TMS_BUILD_TOKEN'] ?? '';
  if (token.isEmpty) {
    stdout.writeln('TMS_BUILD_TOKEN is not set, so the TMS was not told that app $version carries release #${release.number}.');
    return;
  }
  final res = await http.post(Uri.parse('$url/api/v1/projects/$tmsProject/builds'),
      headers: {'Authorization': 'Bearer $token'}, body: jsonEncode({'appVersion': version, 'release': release.number}));
  if (res.statusCode != 204) fail('Built, but the TMS refused the build record (HTTP ${res.statusCode}).');
  stdout.writeln('App $version carries release #${release.number}.');
}

/// Keeps the file's line endings, so an unchanged text gives no diff.
void _write(File f, String text) => f.writeAsStringSync(f.readAsStringSync().contains('\r\n') ? text.replaceAll('\r\n', '\n').replaceAll('\n', '\r\n') : text);
