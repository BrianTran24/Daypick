// The app's texts in the chosen language, and the checks for new TMS releases.
import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';

import '../../domain/entities/language.dart';
import '../../domain/usecases/languages/languages.dart';
import '../../l10n/app_localizations.dart';
import '../../l10n/downloaded_localizations.dart';

/// The Flutter locale for a TMS language code such as vi, pt_BR or zh_Hans.
Locale localeOf(String code) {
  final parts = code.split('_');
  final script = parts.skip(1).where((s) => s.length == 4).firstOrNull;
  final country = parts.skip(1).where((s) => s.length < 4).firstOrNull;
  return Locale.fromSubtags(languageCode: parts.first, scriptCode: script, countryCode: country);
}

class LanguageController extends ChangeNotifier {
  LanguageController(this._languages, {Locale? systemLocale}) : _system = systemLocale ?? PlatformDispatcher.instance.locale {
    _apply();
  }

  final Languages _languages;
  final Locale _system;
  Timer? _timer;
  late AppLocalizations text;
  bool checking = false;

  /// Whether the last check couldn't reach the TMS.
  bool offline = false;

  String get code => _languages.current;
  Locale get locale => localeOf(code);
  int get release => _languages.release;
  bool isOnDevice(String code) => _languages.isOnDevice(code);

  /// English first, then what the TMS offers. The language in use stays listed when it is no longer offered.
  List<LanguageOffer> get choices {
    final offers = _languages.settings.offers.where((o) => o.code != builtInLanguage).toList();
    return [
      const LanguageOffer(builtInLanguage, 'English'),
      ...offers,
      if (code != builtInLanguage && !offers.any((o) => o.code == code)) LanguageOffer(code, code),
    ];
  }

  String get name => choices.firstWhere((o) => o.code == code).name;

  /// The computer's language, offered once when the user has never chosen a language.
  LanguageOffer? get suggestion {
    final s = _languages.settings;
    if (s.chosen != null || s.suggestionClosed) return null;
    return choices.skip(1).where((o) => _matchesSystem(localeOf(o.code))).firstOrNull;
  }

  bool _matchesSystem(Locale offer) {
    if (offer.languageCode != _system.languageCode) return false;
    if (offer.languageCode != 'zh') return offer.countryCode == null || offer.countryCode == _system.countryCode;
    final traditional = _system.scriptCode == 'Hant' || (_system.scriptCode == null && ['TW', 'HK', 'MO'].contains(_system.countryCode));
    return offer.scriptCode == (traditional ? 'Hant' : 'Hans');
  }

  /// Checks now and every six hours.
  void start() {
    unawaited(check());
    _timer = Timer.periodic(const Duration(hours: 6), (_) => check());
  }

  /// Looks for a new release and shows it at once. Being offline is not an error.
  Future<void> check() async {
    if (checking) return;
    checking = true;
    notifyListeners();
    try {
      await _languages.check();
      offline = false;
    } catch (_) {
      offline = true;
    }
    checking = false;
    _apply();
  }

  Future<void> choose(String code) async {
    await _languages.choose(code);
    _apply();
  }

  Future<void> closeSuggestion() async {
    await _languages.closeSuggestion();
    notifyListeners();
  }

  void _apply() {
    text = DownloadedLocalizations.from(code, [_languages.english, _languages.pack]);
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
