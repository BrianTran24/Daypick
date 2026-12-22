import '../../../core/errors.dart';
import '../../entities/language.dart';
import '../../repositories/languages.dart';

/// The chosen language and the packs on this computer. Packs change only when the TMS publishes a
/// new release. A failed download leaves everything as it was.
class Languages {
  Languages._(this._store, this._source, this.bundledRelease, this._settings, this._packs);

  /// [bundledRelease] is the release the built-in English text comes from.
  static Future<Languages> open(LanguageStore store, LanguageSource source, {required int bundledRelease}) async {
    final packs = {for (final p in await store.loadPacks()) p.code: p};
    return Languages._(store, source, bundledRelease, await store.loadSettings(), packs);
  }

  final LanguageStore _store;
  final LanguageSource _source;
  final int bundledRelease;
  LanguageSettings _settings;
  final Map<String, LanguagePack> _packs;
  Future<void> _last = Future.value();

  LanguageSettings get settings => _settings;

  /// The language to show: the chosen one, or English until one is chosen and downloaded.
  String get current => _packs.containsKey(_settings.chosen) ? _settings.chosen! : builtInLanguage;

  /// English newer than the built-in text, if any.
  LanguagePack? get english {
    final p = _packs[builtInLanguage];
    return p != null && p.release > bundledRelease ? p : null;
  }

  LanguagePack? get pack => current == builtInLanguage ? null : _packs[current];

  /// The release the shown texts come from.
  int get release => pack?.release ?? english?.release ?? bundledRelease;

  bool isOnDevice(String code) => code == builtInLanguage || _packs.containsKey(code);

  /// Runs one action at a time, so a check and a choice can't overwrite each other.
  Future<void> _queue(Future<void> Function() action) {
    final next = _last.then((_) => action());
    _last = next.catchError((_) {});
    return next;
  }

  /// Asks the TMS for a newer release and downloads English and the chosen language from it.
  Future<void> check() => _queue(() => _update(_settings.chosen));

  /// Shows [code] from now on, downloading it first if needed.
  Future<void> choose(String code) => _queue(() async {
        if (!isOnDevice(code)) {
          await _update(code);
          if (!isOnDevice(code)) throw AppError(Problem.languageDownloadFailed);
        }
        await _save(_settings.copyWith(chosen: code));
      });

  Future<void> closeSuggestion() => _queue(() => _save(_settings.copyWith(suggestionClosed: true)));

  Future<void> _save(LanguageSettings next) async {
    await _store.saveSettings(next);
    _settings = next;
  }

  Future<void> _update(String? wanted) async {
    final latest = await _source.latest();
    if (latest == null || latest.number < _settings.release) return;
    final fresh = <LanguagePack>[];
    for (final offer in latest.languages) {
      final needed = offer.code == builtInLanguage ? latest.number > bundledRelease : offer.code == wanted;
      if (needed && (_packs[offer.code]?.release ?? 0) < latest.number) {
        fresh.add(await _source.download(latest, offer));
      }
    }
    for (final p in fresh) {
      await _store.savePack(p);
      _packs[p.code] = p;
    }
    await _save(_settings.copyWith(release: latest.number, offers: latest.languages));
  }
}
