// Languages the app can show. English is built in; the others are downloaded from the TMS.

const builtInLanguage = 'en';

final _codePattern = RegExp(r'^[a-z]{2,3}(_[A-Za-z0-9]{2,8})*$');

/// Whether [code] is a language code such as vi or zh_Hans. Codes are used in file names.
bool isLanguageCode(dynamic code) => code is String && _codePattern.hasMatch(code);

/// A language that can be downloaded from one TMS release.
class LanguageOffer {
  const LanguageOffer(this.code, this.name, {this.sha256 = ''});

  final String code, name;

  /// The hash the downloaded file must have.
  final String sha256;
}

/// A numbered TMS release. Numbers only grow.
class LanguageRelease {
  const LanguageRelease(this.number, this.languages);
  final int number;
  final List<LanguageOffer> languages;
}

/// The texts of one language from one release, by key.
class LanguagePack {
  const LanguagePack(this.code, this.release, this.texts);
  final String code;
  final int release;
  final Map<String, String> texts;
}

/// What this computer remembers about languages. It is kept apart from the workspace, so it is
/// never synced or backed up.
class LanguageSettings {
  const LanguageSettings({this.chosen, this.release = 0, this.offers = const [], this.suggestionClosed = false});

  /// The language the user chose, or null if they never did.
  final String? chosen;

  /// The highest release seen. Lower ones are refused.
  final int release;
  final List<LanguageOffer> offers;
  final bool suggestionClosed;

  LanguageSettings copyWith({String? chosen, int? release, List<LanguageOffer>? offers, bool? suggestionClosed}) => LanguageSettings(
        chosen: chosen ?? this.chosen,
        release: release ?? this.release,
        offers: offers ?? this.offers,
        suggestionClosed: suggestionClosed ?? this.suggestionClosed,
      );
}
