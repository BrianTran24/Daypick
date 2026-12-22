// Month and weekday names in the app's language.
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';

/// Loads intl's names on first use.
final Future<void> _symbols = initializeDateFormatting();

/// The intl locale for a TMS language code, or English when intl doesn't know the language.
String _intlLocale(String code) {
  _symbols;
  const names = {'zh_Hans': 'zh_CN', 'zh_Hant': 'zh_TW'};
  for (final name in [names[code] ?? code, code.split('_').first]) {
    if (DateFormat.localeExists(name)) return name;
  }
  return 'en';
}

String monthTitle(DateTime month, String code) {
  final locale = _intlLocale(code);
  return toBeginningOfSentenceCase(DateFormat.yMMMM(locale).format(month), locale);
}

/// Short weekday names, Monday first.
List<String> weekdayNames(String code) {
  final format = DateFormat.E(_intlLocale(code));
  return [for (var d = 1; d <= 7; d++) format.format(DateTime(2024, 1, d))]; // 1 January 2024 is a Monday
}
