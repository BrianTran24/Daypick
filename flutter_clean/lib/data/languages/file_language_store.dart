import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/errors.dart';
import '../../domain/entities/language.dart';
import '../../domain/repositories/languages.dart';
import 'tms_language_source.dart';

/// Keeps languages in the "languages" folder next to the workspace file: settings.json and one
/// file per downloaded language.
class FileLanguageStore implements LanguageStore {
  FileLanguageStore(this.folder);
  final Directory folder;

  static Future<FileLanguageStore> open() async =>
      FileLanguageStore(Directory(p.join((await getApplicationSupportDirectory()).path, 'languages')));

  File get _settings => File(p.join(folder.path, 'settings.json'));

  @override
  Future<LanguageSettings> loadSettings() async {
    try {
      final m = jsonDecode(await _settings.readAsString()) as Map;
      return LanguageSettings(
        chosen: isLanguageCode(m['language']) ? m['language'] as String : null,
        release: m['release'] as int,
        offers: [for (final o in m['offers'] as List) LanguageOffer(o['code'] as String, o['name'] as String)],
        suggestionClosed: m['suggestionClosed'] == true,
      );
    } catch (_) {
      return const LanguageSettings();
    }
  }

  @override
  Future<void> saveSettings(LanguageSettings s) => _write(
      _settings,
      jsonEncode({
        'language': s.chosen,
        'release': s.release,
        'offers': [
          for (final o in s.offers) {'code': o.code, 'name': o.name}
        ],
        'suggestionClosed': s.suggestionClosed,
      }));

  @override
  Future<List<LanguagePack>> loadPacks() async {
    final packs = <LanguagePack>[];
    if (!await folder.exists()) return packs;
    await for (final f in folder.list()) {
      final name = p.basename(f.path);
      if (f is! File || !name.endsWith('.json') || name == 'settings.json') continue;
      try {
        final pack = decodePack(await f.readAsString());
        if ('${pack.code}.json' == name) packs.add(pack);
      } catch (_) {
        // Damaged: it is downloaded again.
      }
    }
    return packs;
  }

  @override
  Future<void> savePack(LanguagePack pack) => _write(File(p.join(folder.path, '${pack.code}.json')), encodePack(pack));

  Future<void> _write(File file, String text) async {
    try {
      await folder.create(recursive: true);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(text, flush: true);
      await tmp.rename(file.path);
    } catch (_) {
      throw AppError(Problem.saveFailedCheckDiskSpaceAnd);
    }
  }
}
