// Helpers of the generated downloaded_localizations.dart.
import '../domain/entities/language.dart';

export '../domain/entities/language.dart' show LanguagePack;

final _placeholder = RegExp(r'\{(\w+)\}');

/// Merges [packs]; later ones win. A text is left out when the app doesn't know its key, when it is
/// blank, or when its placeholders aren't the ones the app fills in.
Map<String, String> usableTexts(List<LanguagePack?> packs, Map<String, List<String>> placeholders) {
  final out = <String, String>{};
  for (final pack in packs.nonNulls) {
    for (final e in pack.texts.entries) {
      final expected = placeholders[e.key];
      if (expected == null || e.value.trim().isEmpty) continue;
      final found = {for (final m in _placeholder.allMatches(e.value)) m.group(1)!};
      if (found.length == expected.length && found.containsAll(expected)) out[e.key] = e.value;
    }
  }
  return out;
}

/// [text] with its placeholders replaced, or null when there is no text.
String? fill(String? text, Map<String, String> values) =>
    text?.replaceAllMapped(_placeholder, (m) => values[m.group(1)] ?? m.group(0)!);
