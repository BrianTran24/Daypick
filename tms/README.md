# Daypick TMS

The translation management system of `../flutter_clean`. English lives in the app
(`flutter_clean/lib/l10n/app_en.arb`) and is built in. The server in `server/` holds the translations,
publishes numbered releases, and the app downloads the other languages from it. `catalog/` holds the
translations a new server starts with.

| Language | Locale | Source of the translations |
| --- | --- | --- |
| English | `en` | `flutter_clean/lib/l10n/app_en.arb` |
| 简体中文 | `zh_Hans` | Taken from the Mac app (`macos/Resources/zh-Hans.lproj`), then translators |
| 繁體中文 | `zh_Hant` | Taken from the Mac app (`macos/Resources/zh-Hant.lproj`), then translators |
| Tiếng Việt | `vi` | Translators (a first full translation is included; review it) |

## Layout

| Path | What it is |
| --- | --- |
| `tms.json` | Settings: where the app and the Mac strings are, which folders to scan, the languages, text to ignore |
| `catalog/app_<locale>.arb` | The starting translations; `x-source` is the English text a translation was made from |
| `tool/tms.dart` | The command-line tool (Dart SDK only, no packages) |
| `todo/` | Work files for translators (not committed) |

## Commands

Run from this folder:

```sh
dart run tool/tms.dart import-mac     # fill missing zh_Hans / zh_Hant from the Mac app's Localizable.strings
dart run tool/tms.dart status         # translated / stale / missing per language
dart run tool/tms.dart todo vi        # write todo/vi.json with what is still to translate (or stale)
dart run tool/tms.dart apply todo/vi.json   # merge the filled file back into the catalog
dart run tool/tms.dart check          # broken placeholders, orphans, text still written in the code (--strict: missing = error)
```

### Everyday flow

1. Add or change a text in `flutter_clean/lib/l10n/app_en.arb`, run `dart run tool/l10n.dart` there
   and use it as `c.t.key`. `check` here lists text still written directly in the code.
2. `tms import -source-only` (in `server/`) sends the English to the server.
3. Translate and approve on the web, then publish a release. Running apps download it by themselves.
4. `dart run tool/package.dart windows` in `flutter_clean` builds the app with the latest release.

Avoid a full `tms import` once people edit on the web: the catalog could replace newer translations.

## Matching the Mac app

The Mac app's `Localizable.strings` use the English text as the key and positional placeholders
(`%1$@`). `import-mac` turns `{name}` into `%1$@` to look a string up, also tries the text ignoring
case, quote style and a final period, and converts the translation back. Today 68 of the 262
strings match; the rest is text the Flutter app words differently.

