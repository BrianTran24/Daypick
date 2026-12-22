// Port of windows/app/sync.cjs: the DPK1 encrypted envelope (PBKDF2-SHA256 + AES-256-GCM, the same
// format the Mac app writes) and the repository catalog / merge logic.
import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:unorm_dart/unorm_dart.dart' as unorm;

import 'github.dart';
import 'model.dart';

const limit = 32 * 1024 * 1024;
const _passMessage = 'Enter a workspace passphrase of at least 12 characters.';

Future<List<int>> _derive(String pass, List<int> salt) {
  final normalized = unorm.nfc(pass);
  // 600,000 rounds take a few seconds in Dart, so run them off the UI isolate.
  return Isolate.run(() async {
    final pbkdf2 = Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: 600000, bits: 256);
    final key = await pbkdf2.deriveKeyFromPassword(password: normalized, nonce: salt);
    return key.extractBytes();
  });
}

Future<List<int>> key(dynamic pass, List<int> salt) {
  check(pass is String && pass.trim().length >= 12, _passMessage);
  return _derive(pass as String, salt);
}

Uint8List _randomBytes(int n) {
  final r = Random.secure();
  return Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));
}

bool _hasMagic(Uint8List b) => b.length >= 4 && utf8.decode(b.sublist(0, 4), allowMalformed: true) == 'DPK1';

/// Encrypts [value] (a list of story lines) into a DPK1 file.
Future<Uint8List> seal(dynamic value, String pass) async {
  final clear = utf8.encode(jsonEncode({'version': 1, 'repos': value}));
  check(clear.length + 48 <= limit, 'The workspace exceeds 32 MB.');
  final head = Uint8List.fromList([...utf8.encode('DPK1'), ..._randomBytes(28)]);
  final k = await key(pass, head.sublist(4, 20));
  final box = await AesGcm.with256bits().encrypt(clear, secretKey: SecretKey(k), nonce: head.sublist(20), aad: head);
  return Uint8List.fromList([...head, ...box.cipherText, ...box.mac.bytes]);
}

/// Decrypts a DPK1 file and returns its payload (story lines, or the repository catalog).
Future<dynamic> open(Uint8List bytes, String pass) async {
  check(bytes.length > 48 && bytes.length <= limit && _hasMagic(bytes), 'Unsupported encryption format.');
  final k = await key(pass, bytes.sublist(4, 20));
  final box = SecretBox(
    bytes.sublist(32, bytes.length - 16),
    nonce: bytes.sublist(20, 32),
    mac: Mac(bytes.sublist(bytes.length - 16)),
  );
  List<int> clear;
  try {
    clear = await AesGcm.with256bits().decrypt(box, secretKey: SecretKey(k), aad: bytes.sublist(0, 32));
  } catch (_) {
    throw AppError('The passphrase is incorrect or the encrypted file is damaged. Nothing was changed.');
  }
  final record = decodeJson(utf8.decode(clear));
  check(record is Map && record['version'] == 1 && record['repos'] != null);
  return record['repos'];
}

dynamic validDirectory(dynamic index) {
  check(index is Map &&
      index['format'] == 2 &&
      index['stories'] is List &&
      (index['stories'] as List).isNotEmpty &&
      index['order'] is List);
  final stories = (index['stories'] as List);
  check(stories.every((s) => s is Map && s['lines'] is List));
  final ids = stories.map((s) => s['id']).toSet();
  final lines = stories.expand((s) => s['lines'] as List).toList();
  final order = index['order'] as List;
  check(ids.length == stories.length &&
      lines.length == order.length &&
      order.toSet().length == lines.length &&
      lines.toSet().length == lines.length &&
      lines.every(order.contains));
  for (final s in stories) {
    check(text(s['id']) &&
        text(s['name']) &&
        sha(s['revision']) &&
        (s['lines'] as List).isNotEmpty &&
        (s['lines'] as List).every((id) => text(id) && (!ids.contains(id) || id == s['id'])));
  }
  if (index['signatures'] != null) check(index['signatures'] is Map);
  return index;
}

bool signatureOK(dynamic s) =>
    text(s) &&
    (s as String).trim() == s &&
    s.length <= 40 &&
    !RegExp(r'[\p{Cc}\p{Cf}]', unicode: true).hasMatch(s);

/// Signatures (display names) stored in the catalog, keyed by GitHub user ID.
Map<String, dynamic> names(dynamic dir) {
  final sigs = dir['signatures'];
  if (sigs is! Map) return {};
  return {
    for (final e in sigs.entries)
      if (RegExp(r'^[1-9]\d*$').hasMatch('${e.key}') && signatureOK(e.value)) '${e.key}': e.value,
  };
}

class Catalog {
  Catalog(this.head, this.index, [this.legacy]);
  final String head;
  final dynamic index;
  final List? legacy;
}

Future<Catalog> catalog(GitRepo repo, dynamic pass) async {
  check(pass is String && pass.trim().length >= 12, _passMessage);
  final head = await repo.head();
  if (head.isEmpty) {
    return Catalog(head, {'format': 2, 'stories': [], 'order': []});
  }
  final raw = await open(await repo.read(head), pass as String);
  if (raw is! List) return Catalog(head, validDirectory(raw));
  final legacy = validate(raw);
  final ids = <dynamic>[];
  for (final l in legacy) {
    final id = storyID(l);
    if (!ids.contains(id)) ids.add(id);
  }
  final stories = [
    for (final id in ids)
      () {
        final ls = legacy.where((l) => storyID(l) == id).toList();
        return {'id': id, 'name': ls[0]['name'], 'lines': ls.map((l) => l['id']).toList(), 'revision': head};
      }()
  ];
  return Catalog(head, validDirectory({'format': 2, 'stories': stories, 'order': legacy.map((l) => l['id']).toList()}), legacy);
}

Future<List> readStory(GitRepo repo, String pass, Catalog cat, dynamic id) async {
  final entries = (cat.index['stories'] as List).where((s) => s['id'] == id);
  check(entries.isNotEmpty, 'The story was removed from the repository. Your local copy was kept.');
  final entry = entries.first;
  final lines = cat.legacy != null
      ? cat.legacy!.where((l) => storyID(l) == id).toList()
      : validate(await open(await repo.read(entry['revision']), pass));
  check(
    same(entry['lines'], lines.map((l) => l['id']).toList()) &&
        lines.every((l) => storyID(l) == id && l['name'] == entry['name']),
    'The story doesn’t match the repository catalog.',
  );
  return lines;
}

/// Writes [lines] and/or a [signature] to the repository as one new encrypted snapshot.
Future<Catalog> write(GitRepo repo, String pass, Catalog cat, List? lines, [Map<String, dynamic>? signature]) async {
  check(cat.legacy == null, 'The legacy full-repository snapshot is read-only. Upgrade on your Mac first, then sync.');
  final index = deepCopy(cat.index) as Map<String, dynamic>;
  var parent = cat.head;
  if (lines != null) {
    validate(lines);
    final id = storyID(lines[0]);
    check(lines.every((l) => storyID(l) == id));
    parent = await repo.stage(await seal(lines, pass), parent);
    final record = {'id': id, 'name': lines[0]['name'], 'lines': lines.map((l) => l['id']).toList(), 'revision': parent};
    final stories = index['stories'] as List;
    final at = stories.indexWhere((s) => s['id'] == id);
    if (at >= 0) {
      (stories[at] as Map).addAll(record);
    } else {
      stories.add(record);
    }
    final all = stories.expand((s) => s['lines'] as List).toList();
    final order = index['order'] as List;
    index['order'] = [...order.where(all.contains), ...all.where((i) => !order.contains(i))];
  }
  if (signature != null) {
    check(signatureOK(signature['name']) && isInt(signature['id']) && signature['id'] > 0,
        'A signature must be 1 to 40 characters.');
    index['signatures'] = {...?(index['signatures'] as Map?)?.cast<String, dynamic>(), '${signature['id']}': signature['name']};
  }
  final head = await repo.stage(await seal(validDirectory(index), pass), parent);
  await repo.publish(head, cat.head);
  return Catalog(head, index);
}

class SyncResult {
  SyncResult(this.lines, this.signatures, this.changed);
  final List lines;
  final Map<String, dynamic> signatures;
  final bool changed;
}

Future<SyncResult> synchronize(GitRepo repo, String pass, Map link, List local, bool canWrite, [List otherLines = const []]) async {
  final cat = await catalog(repo, pass);
  final remote = await readStory(repo, pass, cat, link['id']);
  final result = merge(link['base'], local, remote);
  check(result.every((line) => storyID(line) == link['id']));
  check(
    result.every((line) => line['name'] == remote[0]['name'] && line['nameChangedAt'] == remote[0]['nameChangedAt']),
    'The shared story name has changed. Check it on your Mac, then sync again.',
  );
  validate([...otherLines, ...result]);
  final changed = !same(remote, result);
  if (changed) {
    check(canWrite, 'This account doesn’t have write access. Your local changes were kept.');
    await write(repo, pass, cat, result);
  }
  return SyncResult(result, names(cat.index), changed);
}
