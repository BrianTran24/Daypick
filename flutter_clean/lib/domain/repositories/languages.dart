import '../entities/language.dart';

/// Published translations.
abstract interface class LanguageSource {
  /// The latest release, or null when nothing has been published. Throws an AppError when it can't
  /// be reached or its signature is wrong.
  Future<LanguageRelease?> latest();

  /// Downloads one language of [release] and checks it. Throws an AppError on failure.
  Future<LanguagePack> download(LanguageRelease release, LanguageOffer offer);
}

/// Downloaded languages and the language choice on this computer.
abstract interface class LanguageStore {
  Future<LanguageSettings> loadSettings();
  Future<void> saveSettings(LanguageSettings settings);

  /// Every readable pack. Damaged files are skipped; they are downloaded again.
  Future<List<LanguagePack>> loadPacks();
  Future<void> savePack(LanguagePack pack);
}
