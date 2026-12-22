# Daypick TMS

The translation management system of `../flutter_clean`. The catalog in `catalog/` is the single
place where the app's text and its translations live; the app only receives generated copies.

| Language | Locale | Source of the translations |
| --- | --- | --- |
| English | `en` | The app's source code (the template) |
| 简体中文 | `zh_Hans` | Taken from the Mac app (`macos/Resources/zh-Hans.lproj`), then translators |
| 繁體中文 | `zh_Hant` | Taken from the Mac app (`macos/Resources/zh-Hant.lproj`), then translators |
| Tiếng Việt | `vi` | Translators (a first full translation is included; review it) |

## Layout

| Path | What it is |
| --- | --- |
| `tms.json` | Settings: where the app and the Mac strings are, which folders to scan, the languages, text to ignore |
| `catalog/app_<locale>.arb` | The catalog. `app_en.arb` lists every string with its placeholders and where it is used (`x-used`). The other files hold translations; `x-source` is the English text a translation was made from |
| `tool/tms.dart` | The command-line tool (Dart SDK only, no packages) |
| `todo/` | Work files for translators (not committed) |

## Commands

Run from this folder:

```sh
dart run tool/tms.dart extract        # find the UI text in flutter_clean and update catalog/app_en.arb
dart run tool/tms.dart import-mac     # fill missing zh_Hans / zh_Hant from the Mac app's Localizable.strings
dart run tool/tms.dart status         # translated / stale / missing per language
dart run tool/tms.dart todo vi        # write todo/vi.json with what is still to translate (or stale)
dart run tool/tms.dart apply todo/vi.json   # merge the filled file back into the catalog
dart run tool/tms.dart check          # broken placeholders, orphans, catalog out of date (--strict: missing = error)
dart run tool/tms.dart export         # write lib/l10n/app_*.arb and l10n.yaml into flutter_clean
```

### Everyday flow

1. Change UI text in `flutter_clean`.
2. `extract`: new text gets a key, changed text keeps its key, removed text is dropped from every
   language. Translations whose English changed are reported as stale.
3. `import-mac`, then `todo <locale>` → translate the `translation` fields (keep every `{placeholder}`)
   → `apply`.
4. `check`, then `export`.

## How text is found

`extract` reads every Dart string literal under the folders in `tms.json` (`sources`) and keeps the
ones that look like text for people: they contain a space or start with a capital letter. It skips
imports, keys and paths, all-caps tokens (HTTP verbs, `DPK1`), Chinese values that are stored data
shared with the Mac app, files in `ignoreFiles` (the starting workspace and stored activity names)
and exact strings in `ignore`. Interpolations become ICU placeholders: `'Syncing “${l.name}”…'`
becomes `Syncing “{name}”…`.

Keys are made from the first words of the English text (`Sign in to GitHub` → `signInToGithub`)
and never change once created, so translations survive edits elsewhere. A key that would be a Dart
reserved word gets `Label` appended (`continueLabel`).

## Matching the Mac app

The Mac app's `Localizable.strings` use the English text as the key and positional placeholders
(`%1$@`). `import-mac` turns `{name}` into `%1$@` to look a string up, also tries the text ignoring
case, quote style and a final period, and converts the translation back. Today 68 of the 262
strings match; the rest is text the Flutter app words differently.

## Using the translations in flutter_clean

`export` writes the ARB files and `l10n.yaml` for Flutter's `gen-l10n` (it also writes `app_zh.arb`,
which gen-l10n requires as the fallback of `zh_Hans` / `zh_Hant`). To switch the app to them:

1. In `flutter_clean/pubspec.yaml` add `flutter_localizations: {sdk: flutter}` and `intl: any` under
   `dependencies`, and `generate: true` under `flutter:`.
2. In `MaterialApp` set `localizationsDelegates: AppLocalizations.localizationsDelegates` and
   `supportedLocales: AppLocalizations.supportedLocales`.
3. Replace each literal with its key, for example `Text('Sign in to GitHub')` →
   `Text(AppLocalizations.of(context).signInToGithub)`. Messages written in the domain layer
   (`AppError`) need a code instead of English text so the UI can look them up.

Until step 3 is done the app keeps showing English, and `extract` keeps finding the text in code.
