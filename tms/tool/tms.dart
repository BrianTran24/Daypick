// Daypick TMS: the translation catalog of flutter_clean.
//
//   dart run tool/tms.dart extract        Find the UI text in the app and update catalog/app_en.arb
//   dart run tool/tms.dart import-mac     Fill missing translations from the Mac app's Localizable.strings
//   dart run tool/tms.dart status         Show how much of each language is translated
//   dart run tool/tms.dart todo <locale>  Write todo/<locale>.json with the strings still to translate
//   dart run tool/tms.dart apply <file>   Merge a filled todo file into the catalog
//   dart run tool/tms.dart check          Fail on broken placeholders, stale or orphaned translations
//   dart run tool/tms.dart export         Write the ARB files and l10n.yaml into the app for gen-l10n
//
// Run from the tms folder. Uses only the Dart SDK.
import 'dart:convert';
import 'dart:io';

late final Map<String, dynamic> config;
late final Directory root;

void main(List<String> args) {
  root = File.fromUri(Platform.script).parent.parent;
  config = jsonDecode(File(_path('tms.json')).readAsStringSync()) as Map<String, dynamic>;
  final command = args.isEmpty ? 'help' : args.first;
  switch (command) {
    case 'extract':
      extract();
    case 'import-mac':
      importMac();
    case 'status':
      status();
    case 'todo':
      if (args.length < 2) _fail('Usage: todo <locale>');
      todo(args[1]);
    case 'apply':
      if (args.length < 2) _fail('Usage: apply <file>');
      apply(args[1]);
    case 'check':
      exit(check(strict: args.contains('--strict')) ? 0 : 1);
    case 'export':
      export();
    default:
      stdout.writeln(File.fromUri(Platform.script).readAsLinesSync().takeWhile((l) => l.startsWith('//')).join('\n'));
  }
}

// ---- paths and catalog files -----------------------------------------------------------------

String _path(String relative) => root.uri.resolve(relative).toFilePath();
String get _appDir => _path('${config['app']}/');
String get sourceLocale => config['sourceLocale'] as String;
Map<String, dynamic> get locales => config['locales'] as Map<String, dynamic>;
Iterable<String> get targets => locales.keys.where((l) => l != sourceLocale);

Never _fail(String message) {
  stderr.writeln(message);
  exit(2);
}

File _catalogFile(String locale) => File(_path('catalog/app_$locale.arb'));

/// A catalog: messages in order, plus their "@key" metadata.
class Catalog {
  Catalog(this.locale, this.messages, this.meta);
  final String locale;
  final Map<String, String> messages;
  final Map<String, Map<String, dynamic>> meta;

  static Catalog load(String locale) {
    final f = _catalogFile(locale);
    if (!f.existsSync()) return Catalog(locale, {}, {});
    final raw = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
    final messages = <String, String>{};
    final meta = <String, Map<String, dynamic>>{};
    for (final e in raw.entries) {
      if (e.key.startsWith('@@')) continue;
      if (e.key.startsWith('@')) {
        meta[e.key.substring(1)] = (e.value as Map).cast<String, dynamic>();
      } else {
        messages[e.key] = e.value as String;
      }
    }
    return Catalog(locale, messages, meta);
  }

  Map<String, dynamic> toArb({bool withMeta = true, Iterable<String>? order}) => {
    '@@locale': locale,
    for (final k in order ?? messages.keys)
      if (messages.containsKey(k)) ...{k: messages[k], if (withMeta && meta[k] != null) '@$k': meta[k]},
  };

  void save() {
    _catalogFile(locale).parent.createSync(recursive: true);
    _catalogFile(locale).writeAsStringSync('${const JsonEncoder.withIndent('  ').convert(toArb())}\n');
  }
}

final _placeholder = RegExp(r'\{(\w+)\}');
List<String> placeholdersOf(String message) => [for (final m in _placeholder.allMatches(message)) m.group(1)!];

// ---- extract ---------------------------------------------------------------------------------

/// A piece of UI text found in the source.
class Found {
  Found(this.message, this.placeholders, this.where);
  final String message;
  final List<String> placeholders;
  final String where;
}

/// Reads Dart string literals, including those nested inside interpolations.
class _Lexer {
  _Lexer(this.src, this.file);
  final String src;
  final String file;
  final out = <Found>[];
  var i = 0;

  int _line(int at) => '\n'.allMatches(src.substring(0, at)).length + 1;

  void run() {
    while (i < src.length) {
      final c = src[i];
      if (src.startsWith('//', i)) {
        i = src.indexOf('\n', i);
        if (i < 0) return;
      } else if (src.startsWith('/*', i)) {
        i = src.indexOf('*/', i) + 2;
      } else if (c == "'" || c == '"') {
        final raw = i > 0 && src[i - 1] == 'r';
        final start = i;
        final parts = _string();
        final lineStart = src.lastIndexOf('\n', start) + 1;
        final lineText = src.substring(lineStart, src.indexOf('\n', start) < 0 ? src.length : src.indexOf('\n', start));
        if (!raw && !RegExp(r'^\s*(import|export|part)\b').hasMatch(lineText)) _consider(parts, start);
      } else {
        i++;
      }
    }
  }

  /// Parses a literal at [i]. Returns text pieces and interpolation expressions (as `\u0000expr`).
  List<String> _string() {
    final q = src[i];
    final triple = src.startsWith(q * 3, i);
    final close = triple ? q * 3 : q;
    i += close.length;
    final parts = <String>[];
    final buf = StringBuffer();
    while (i < src.length && !src.startsWith(close, i)) {
      final c = src[i];
      if (c == r'\' && i + 1 < src.length) {
        final n = src[i + 1];
        buf.write(switch (n) {
          'n' => '\n',
          't' => '\t',
          _ => n,
        });
        i += 2;
      } else if (c == r'$' && i + 1 < src.length && src[i + 1] == '{') {
        parts.add(buf.toString());
        buf.clear();
        i += 2;
        final exprStart = i;
        var depth = 1;
        while (i < src.length && depth > 0) {
          final d = src[i];
          if (d == "'" || d == '"') {
            // A literal inside the interpolation is text of its own.
            final nestedStart = i;
            _consider(_string(), nestedStart);
            continue;
          }
          if (d == '{') depth++;
          if (d == '}') depth--;
          i++;
        }
        parts.add('\u0000${src.substring(exprStart, i - 1)}');
      } else if (c == r'$' && i + 1 < src.length && RegExp(r'[A-Za-z_]').hasMatch(src[i + 1])) {
        parts.add(buf.toString());
        buf.clear();
        final m = RegExp(r'[A-Za-z_]\w*').matchAsPrefix(src, i + 1)!;
        parts.add('\u0000${m.group(0)}');
        i = m.end;
      } else {
        buf.write(c);
        i++;
      }
    }
    i += close.length;
    parts.add(buf.toString());
    return parts.where((p) => p.isNotEmpty).toList();
  }

  void _consider(List<String> parts, int at) {
    final names = <String>[];
    final msg = StringBuffer();
    for (final p in parts) {
      if (p.startsWith('\u0000')) {
        var name = _nameFor(p.substring(1));
        var n = 2;
        final base = name;
        while (names.contains(name)) {
          name = '$base${n++}';
        }
        names.add(name);
        msg.write('{$name}');
      } else {
        msg.write(p);
      }
    }
    final text = msg.toString();
    final plain = text.replaceAll(_placeholder, '');
    if (!_isUiText(text, plain)) return;
    out.add(Found(text, names, '$file:${_line(at)}'));
  }
}

String _nameFor(String expr) {
  var cleaned = expr.split('?').first.split('!').first.split('[').first.trim();
  // Drop a trailing method call: i.id.substring(0, 8) is about i.id.
  cleaned = cleaned.replaceFirst(RegExp(r'\.\w+\(.*\)$'), '').split('(').first;
  final last = cleaned.split('.').last.replaceAll(RegExp(r'\W'), '');
  if (last == 'length') return 'count';
  if (RegExp(r'^[a-z][A-Za-z0-9]*$').hasMatch(last)) return last;
  return 'value';
}

bool _isUiText(String text, String plain) {
  if ((config['ignore'] as List).contains(text)) return false;
  if (RegExp(r'^[A-Z0-9_ -]+$').hasMatch(plain)) return false; // HTTP verbs, format magic
  if (!RegExp(r'[A-Za-z]{2}').hasMatch(plain)) return false;
  if (RegExp(r'[\u3400-\u9fff]').hasMatch(plain)) return false; // stored values shared with the Mac app
  if (RegExp(r'^[a-z0-9_.:/@\-]+$').hasMatch(plain)) return false; // keys, ids, paths
  if (RegExp(r'^(https?://|/|\^|package:|dart:)').hasMatch(plain)) return false;
  if (RegExp(r'^[a-z]+[A-Z]\w*$').hasMatch(plain)) return false; // identifiers
  return plain.contains(' ') || RegExp(r'^[A-Z]').hasMatch(plain.trim());
}

/// Reserved words (and localeName) can't be getter names in the generated AppLocalizations.
const _reserved = {
  'assert',
  'break',
  'case',
  'catch',
  'class',
  'const',
  'continue',
  'default',
  'do',
  'else',
  'enum',
  'extends',
  'false',
  'final',
  'finally',
  'for',
  'if',
  'in',
  'is',
  'new',
  'null',
  'rethrow',
  'return',
  'super',
  'switch',
  'this',
  'throw',
  'true',
  'try',
  'var',
  'void',
  'while',
  'with',
  'localeName',
};

String keyFor(String message, Set<String> taken) {
  final words = message
      .replaceAll(_placeholder, ' ')
      .replaceAll(RegExp(r'[^A-Za-z0-9 ]'), ' ')
      .split(' ')
      .where((w) => w.isNotEmpty)
      .take(6)
      .toList();
  var key = words.isEmpty
      ? 'text'
      : [
          words.first.toLowerCase(),
          for (final w in words.skip(1)) w[0].toUpperCase() + w.substring(1).toLowerCase(),
        ].join();
  if (RegExp(r'^[0-9]').hasMatch(key)) key = 'n$key';
  if (_reserved.contains(key)) key = '${key}Label';
  var candidate = key;
  var n = 2;
  while (taken.contains(candidate)) {
    candidate = '$key${n++}';
  }
  return candidate;
}

List<Found> scan() {
  final found = <Found>[];
  final ignoreFiles = (config['ignoreFiles'] as List? ?? const []).cast<String>();
  for (final dir in (config['sources'] as List).cast<String>()) {
    final d = Directory('$_appDir$dir');
    if (!d.existsSync()) _fail('Missing ${d.path}. Check "app" in tms.json.');
    final files = d.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')).toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final f in files) {
      final rel = f.path.substring(_appDir.length).replaceAll(r'\', '/');
      if (ignoreFiles.contains(rel)) continue;
      final lexer = _Lexer(f.readAsStringSync(), rel)..run();
      found.addAll(lexer.out);
    }
  }
  return found;
}

void extract() {
  final en = Catalog.load(sourceLocale);
  final byText = {for (final e in en.messages.entries) e.value: e.key};
  final next = <String, String>{};
  final meta = <String, Map<String, dynamic>>{};
  for (final f in scan()) {
    final key =
        byText[f.message] ??
        next.entries.where((e) => e.value == f.message).map((e) => e.key).firstOrNull ??
        keyFor(f.message, {...en.messages.keys, ...next.keys});
    if (next.containsKey(key)) {
      (meta[key]!['x-used'] as List).add(f.where);
      continue;
    }
    next[key] = f.message;
    meta[key] = {
      if (f.placeholders.isNotEmpty)
        'placeholders': {
          for (final p in f.placeholders) p: {'type': 'String'},
        },
      'x-used': [f.where],
    };
  }
  final added = next.keys.where((k) => !en.messages.containsKey(k)).toList();
  final removed = en.messages.keys.where((k) => !next.containsKey(k)).toList();
  final out = Catalog(sourceLocale, next, meta)..save();
  // Translations follow the source: drop keys that no longer exist.
  for (final l in targets) {
    final c = Catalog.load(l);
    for (final k in removed) {
      c.messages.remove(k);
      c.meta.remove(k);
    }
    Catalog(l, {
      for (final k in out.messages.keys)
        if (c.messages.containsKey(k)) k: c.messages[k]!,
    }, c.meta).save();
  }
  stdout.writeln('${next.length} strings · ${added.length} new · ${removed.length} removed');
  for (final k in added.take(20)) {
    stdout.writeln('  + $k: ${next[k]}');
  }
  if (added.length > 20) stdout.writeln('  … and ${added.length - 20} more');
  for (final k in removed) {
    stdout.writeln('  - $k');
  }
}

// ---- the Mac app's Localizable.strings ---------------------------------------------------------

Map<String, String> readStrings(File f) {
  final s = f.readAsStringSync();
  final out = <String, String>{};
  var i = 0;
  String? pendingKey;
  String readQuoted() {
    final b = StringBuffer();
    i++;
    while (i < s.length && s[i] != '"') {
      if (s[i] == r'\' && i + 1 < s.length) {
        final n = s[i + 1];
        b.write(switch (n) {
          'n' => '\n',
          't' => '\t',
          _ => n,
        });
        i += 2;
      } else {
        b.write(s[i++]);
      }
    }
    i++;
    return b.toString();
  }

  while (i < s.length) {
    if (s.startsWith('/*', i)) {
      i = s.indexOf('*/', i) + 2;
    } else if (s.startsWith('//', i)) {
      i = s.indexOf('\n', i);
      if (i < 0) break;
    } else if (s[i] == '"') {
      final q = readQuoted();
      if (pendingKey == null) {
        pendingKey = q;
      } else {
        out[pendingKey] = q;
        pendingKey = null;
      }
    } else {
      i++;
    }
  }
  return out;
}

/// Our "{name}" placeholders as the Mac app's positional "%1$@".
String toMac(String message) {
  var n = 0;
  return message.replaceAllMapped(_placeholder, (_) => '%${++n}\$@');
}

/// A Mac translation back to our placeholders; null if its placeholders don't fit.
String? fromMac(String translated, List<String> names) {
  final positional = RegExp(r'%(\d+)\$@');
  var ok = true;
  var plainIndex = 0;
  var out = translated.replaceAllMapped(positional, (m) {
    final i = int.parse(m.group(1)!) - 1;
    if (i >= names.length) ok = false;
    return ok ? '{${names[i]}}' : '';
  });
  out = out.replaceAllMapped(RegExp(r'%@'), (_) => plainIndex < names.length ? '{${names[plainIndex++]}}' : '');
  if (!ok) return null;
  final used = placeholdersOf(out).toSet();
  return used.length == names.toSet().length ? out : null;
}

void importMac() {
  final en = Catalog.load(sourceLocale);
  final base = _path('${config['macStrings']}/');
  for (final l in targets) {
    final folder = locales[l]['mac'] as String?;
    if (folder == null) continue;
    final f = File('$base$folder/Localizable.strings');
    if (!f.existsSync()) {
      stdout.writeln('$l: ${f.path} not found, skipped');
      continue;
    }
    final mac = readStrings(f);
    // Also match ignoring case, curly quotes and a final period: 'New Task' fills 'New task'.
    String loose(String s) => s.toLowerCase().replaceAll(RegExp('[“”"]'), '"').replaceAll(RegExp(r'[.。]$'), '').trim();
    final macLoose = <String, String>{};
    final enMac = readStrings(File('$base${locales[sourceLocale]['mac']}/Localizable.strings'));
    for (final k in mac.keys) {
      macLoose.putIfAbsent(loose(enMac[k] ?? k), () => k);
    }
    final c = Catalog.load(l);
    var filled = 0;
    for (final e in en.messages.entries) {
      if (c.messages.containsKey(e.key)) continue;
      final names = placeholdersOf(e.value);
      final candidates = [toMac(e.value), e.value.replaceAll(_placeholder, '%@')];
      for (final k in [...candidates, for (final x in candidates) macLoose[loose(x)]].whereType<String>()) {
        final t = mac[k];
        if (t == null) continue;
        final converted = fromMac(t, names);
        if (converted == null) continue;
        c.messages[e.key] = converted;
        c.meta[e.key] = {'x-source': e.value, 'x-origin': 'mac'};
        filled++;
        break;
      }
    }
    Catalog(l, {
      for (final k in en.messages.keys)
        if (c.messages.containsKey(k)) k: c.messages[k]!,
    }, c.meta).save();
    stdout.writeln('$l: $filled translations taken from the Mac app');
  }
}

// ---- status, todo, apply, check --------------------------------------------------------------

void status() {
  final en = Catalog.load(sourceLocale);
  stdout.writeln('${en.messages.length} source strings ($sourceLocale)\n');
  stdout.writeln(
    '${'locale'.padRight(10)}${'name'.padRight(14)}${'done'.padLeft(6)}${'stale'.padLeft(7)}${'missing'.padLeft(9)}${'%'.padLeft(6)}',
  );
  for (final l in targets) {
    final c = Catalog.load(l);
    final done = en.messages.keys.where((k) => c.messages.containsKey(k)).length;
    final stale = en.messages.keys
        .where((k) => c.messages.containsKey(k) && c.meta[k]?['x-source'] != en.messages[k])
        .length;
    final pct = en.messages.isEmpty ? 100 : (100 * done / en.messages.length).round();
    stdout.writeln(
      '${l.padRight(10)}${'${locales[l]['name']}'.padRight(14)}${'$done'.padLeft(6)}${'$stale'.padLeft(7)}${'${en.messages.length - done}'.padLeft(9)}${'$pct'.padLeft(6)}',
    );
  }
}

void todo(String locale) {
  if (!targets.contains(locale)) _fail('Unknown locale $locale. Add it to tms.json first.');
  final en = Catalog.load(sourceLocale);
  final c = Catalog.load(locale);
  final items = {
    for (final e in en.messages.entries)
      if (!c.messages.containsKey(e.key) || c.meta[e.key]?['x-source'] != e.value)
        e.key: {
          'source': e.value,
          'translation': c.messages[e.key] ?? '',
          if (placeholdersOf(e.value).isNotEmpty) 'keep': placeholdersOf(e.value).map((p) => '{$p}').join(' '),
        },
  };
  final f = File(_path('todo/$locale.json'))..parent.createSync(recursive: true);
  f.writeAsStringSync('${const JsonEncoder.withIndent('  ').convert({'locale': locale, 'items': items})}\n');
  stdout.writeln('${items.length} strings to translate → ${f.path}');
}

void apply(String file) {
  final data = jsonDecode(File(file).readAsStringSync()) as Map<String, dynamic>;
  final locale = data['locale'] as String;
  final en = Catalog.load(sourceLocale);
  final c = Catalog.load(locale);
  var applied = 0;
  final problems = <String>[];
  for (final e in (data['items'] as Map<String, dynamic>).entries) {
    final t = '${e.value['translation']}'.trim();
    final source = en.messages[e.key];
    if (t.isEmpty || source == null) continue;
    if (!_samePlaceholders(source, t)) {
      problems.add('${e.key}: keep the placeholders ${placeholdersOf(source).map((p) => '{$p}').join(' ')}');
      continue;
    }
    c.messages[e.key] = t;
    c.meta[e.key] = {'x-source': source};
    applied++;
  }
  Catalog(locale, {
    for (final k in en.messages.keys)
      if (c.messages.containsKey(k)) k: c.messages[k]!,
  }, c.meta).save();
  stdout.writeln('$locale: $applied translations applied');
  for (final p in problems) {
    stdout.writeln('  ! $p');
  }
}

bool _samePlaceholders(String a, String b) {
  final x = placeholdersOf(a).toSet(), y = placeholdersOf(b).toSet();
  return x.length == y.length && x.containsAll(y);
}

bool check({bool strict = false}) {
  final en = Catalog.load(sourceLocale);
  var ok = true;
  void problem(String s) {
    ok = false;
    stdout.writeln('✗ $s');
  }

  for (final k in en.messages.keys.where(_reserved.contains)) {
    problem('$k is a Dart keyword. Rename it in every catalog file.');
  }
  final inCode = {for (final f in scan()) f.message};
  for (final e in en.messages.entries) {
    if (!inCode.contains(e.value)) problem('$sourceLocale/${e.key} is no longer in the app. Run extract.');
  }
  final known = en.messages.values.toSet();
  final newText = inCode.where((t) => !known.contains(t)).length;
  if (newText > 0) problem('$newText strings in the app are not in the catalog. Run extract.');
  for (final l in targets) {
    final c = Catalog.load(l);
    var missing = 0;
    for (final e in en.messages.entries) {
      final t = c.messages[e.key];
      if (t == null) {
        missing++;
        continue;
      }
      if (!_samePlaceholders(e.value, t)) problem('$l/${e.key}: placeholders differ from English.');
      if (c.meta[e.key]?['x-source'] != e.value)
        stdout.writeln('! $l/${e.key}: English changed since it was translated.');
    }
    for (final k in c.messages.keys) {
      if (!en.messages.containsKey(k)) problem('$l/$k has no English source.');
    }
    if (missing > 0) {
      if (strict) {
        problem('$l: $missing strings not translated.');
      } else {
        stdout.writeln('· $l: $missing strings not translated yet (falls back to English).');
      }
    }
  }
  stdout.writeln(ok ? '✓ Catalog is consistent.' : 'Catalog has problems.');
  return ok;
}

// ---- export ------------------------------------------------------------------------------------

void export() {
  if (!check()) _fail('Fix the problems above before exporting.');
  final en = Catalog.load(sourceLocale);
  final out = Directory('$_appDir${config['exportDir']}')..createSync(recursive: true);
  const encoder = JsonEncoder.withIndent('  ');
  void write(String locale, Map<String, dynamic> arb) =>
      File('${out.path}/app_$locale.arb').writeAsStringSync('${encoder.convert({...arb, '@@locale': locale})}\n');

  // The template keeps placeholders and descriptions; translations carry text only.
  write(sourceLocale, {
    '@@locale': sourceLocale,
    for (final k in en.messages.keys) ...{
      k: en.messages[k],
      '@$k': {
        'description': 'Used in ${(en.meta[k]?['x-used'] as List?)?.join(', ') ?? 'the app'}',
        if (en.meta[k]?['placeholders'] != null) 'placeholders': en.meta[k]!['placeholders'],
      },
    },
  });
  final written = <String>{sourceLocale};
  for (final l in targets) {
    final c = Catalog.load(l);
    write(l, c.toArb(withMeta: false, order: en.messages.keys));
    written.add(l);
  }
  // gen-l10n needs a language-only file for every script or region variant (zh for zh_Hans).
  for (final l in written.toList()) {
    final lang = l.split('_').first;
    if (lang != l && !written.contains(lang)) {
      write(lang, Catalog.load(l).toArb(withMeta: false, order: en.messages.keys));
      written.add(lang);
    }
  }
  final yaml = File('${_appDir}l10n.yaml');
  if (!yaml.existsSync()) {
    yaml.writeAsStringSync(
      'arb-dir: ${config['exportDir']}\n'
      'template-arb-file: app_$sourceLocale.arb\n'
      'output-localization-file: app_localizations.dart\n'
      'output-class: AppLocalizations\n'
      'nullable-getter: false\n',
    );
  }
  stdout.writeln('Wrote ${written.map((l) => 'app_$l.arb').join(', ')} to ${out.path}');
}
