// The repository catalog (format 2): an encrypted index of the stories in the repository, each
// story stored as its own encrypted snapshot commit. Also reads the legacy format, where one
// snapshot held every story, read-only.
import '../../core/errors.dart';
import '../../core/json.dart';
import '../../domain/entities/catalog.dart';
import '../../domain/entities/github.dart';
import '../../domain/entities/story_line.dart';
import '../../domain/repositories/envelope_cipher.dart';
import '../../domain/repositories/github_gateway.dart';
import '../../domain/rules/signature.dart';
import '../../domain/rules/validation.dart';
import '../crypto/dpk1_cipher.dart';
import 'git_repository.dart';

/// Checks a decrypted catalog index and returns it.
Json validDirectory(dynamic index) {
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
    check(isText(s['id']) &&
        isText(s['name']) &&
        isSha(s['revision']) &&
        (s['lines'] as List).isNotEmpty &&
        (s['lines'] as List).every((id) => isText(id) && (!ids.contains(id) || id == s['id'])));
  }
  if (index['signatures'] != null) check(index['signatures'] is Map);
  return (index as Map).cast<String, dynamic>();
}

class EncryptedStoryStore implements SharedStoryStore {
  EncryptedStoryStore(this._branch, this._cipher, this._pass);

  final SyncBranch _branch;
  final EnvelopeCipher _cipher;
  final String? _pass;

  String get _passphrase {
    checkPassphrase(_pass);
    return _pass!;
  }

  @override
  Future<bool> isEmpty() async => (await _branch.head()).isEmpty;

  @override
  Future<StoryCatalog> catalog() async {
    final pass = _passphrase;
    final head = await _branch.head();
    if (head.isEmpty) return StoryCatalog(head, {'format': 2, 'stories': [], 'order': []});
    final raw = await _cipher.open(await _branch.read(head), pass);
    if (raw is! List) return StoryCatalog(head, validDirectory(raw));

    // Legacy snapshot: one list of every line. Present it as a catalog.
    final legacy = validate(raw).cast<Json>();
    final ids = <dynamic>[];
    for (final l in legacy) {
      final id = storyIdOf(l);
      if (!ids.contains(id)) ids.add(id);
    }
    final stories = [
      for (final id in ids)
        () {
          final ls = legacy.where((l) => storyIdOf(l) == id).toList();
          return {'id': id, 'name': ls[0]['name'], 'lines': ls.map((l) => l['id']).toList(), 'revision': head};
        }()
    ];
    return StoryCatalog(
      head,
      validDirectory({'format': 2, 'stories': stories, 'order': legacy.map((l) => l['id']).toList()}),
      legacy,
    );
  }

  @override
  Future<List<Json>> readStory(StoryCatalog cat, String storyId) async {
    final entries = (cat.index['stories'] as List).where((s) => s['id'] == storyId);
    check(entries.isNotEmpty, 'The story was removed from the repository. Your local copy was kept.');
    final entry = entries.first;
    final List lines = cat.legacy != null
        ? cat.legacy!.where((l) => storyIdOf(l) == storyId).toList()
        : validate(await _cipher.open(await _branch.read(entry['revision']), _passphrase));
    check(
      same(entry['lines'], lines.map((l) => l['id']).toList()) &&
          lines.every((l) => storyIdOf(l) == storyId && l['name'] == entry['name']),
      'The story doesn’t match the repository catalog.',
    );
    return lines.cast<Json>();
  }

  @override
  Future<StoryCatalog> write(StoryCatalog cat, {List<Json>? lines, Signature? signature}) async {
    check(cat.legacy == null, 'The legacy full-repository snapshot is read-only. Upgrade on your Mac first, then sync.');
    final pass = _passphrase;
    final index = deepCopy(cat.index) as Json;
    var parent = cat.head;
    if (lines != null) {
      validate(lines);
      final id = storyIdOf(lines[0]);
      check(lines.every((l) => storyIdOf(l) == id));
      parent = await _branch.stage(await _cipher.seal(lines, pass), parent);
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
      check(signatureOK(signature.name) && signature.userId > 0 && isInt(signature.userId),
          'A signature must be 1 to 40 characters.');
      index['signatures'] = {
        ...?(index['signatures'] as Map?)?.cast<String, dynamic>(),
        '${signature.userId}': signature.name,
      };
    }
    final head = await _branch.stage(await _cipher.seal(validDirectory(index), pass), parent);
    await _branch.publish(head, cat.head);
    return StoryCatalog(head, index);
  }
}
