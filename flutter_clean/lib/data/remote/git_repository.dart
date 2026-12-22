// One GitHub repository: permissions, collaborators, and the git objects of the encrypted
// 'daypick-sync' branch. Each commit on that branch holds exactly one file, daypick.enc.
import 'dart:convert';
import 'dart:typed_data';

import '../../core/errors.dart';
import '../../core/json.dart';
import '../../domain/entities/github.dart';
import '../../domain/repositories/envelope_cipher.dart';
import '../../domain/repositories/github_gateway.dart';
import '../../domain/rules/github_names.dart';
import 'encrypted_story_store.dart';
import 'http_client.dart';

final _sha = RegExp(r'^[0-9a-f]{40}$');
bool isSha(dynamic s) => s is String && _sha.hasMatch(s);

/// Reads and writes git objects of the sync branch.
abstract interface class SyncBranch {
  /// The commit the sync branch points to, or '' if the branch doesn't exist yet.
  Future<String> head();

  /// The encrypted file of commit [rev].
  Future<Uint8List> read(String rev);

  /// Creates a commit holding [bytes] on top of [parent] and returns its sha. The branch doesn't move.
  Future<String> stage(Uint8List bytes, String? parent);

  /// Moves the branch to [next], only if it still points at [base].
  Future<void> publish(String next, String base);
}

class GitHubRepository implements RemoteRepository, SyncBranch {
  GitHubRepository(this._api, this.name, this._cipher);

  final GitHubApi _api;
  final EnvelopeCipher _cipher;
  @override
  final String name;

  Future<dynamic> _call(String path, {String method = 'GET', Object? body, bool missing = false}) =>
      _api.call('/repos/$name$path', method: method, body: body, missing: missing);

  @override
  SharedStoryStore stories(String? passphrase) => EncryptedStoryStore(this, _cipher, passphrase);

  @override
  Future<RepositoryInfo> info() async {
    final r = await _call('');
    check(r is Map && repoName(r['full_name']) == name && isInt(r['id']), 'The repository address has changed. Check it again.');
    return RepositoryInfo({
      'name': name,
      'id': r['id'],
      'private': r['private'],
      'admin': r['permissions']?['admin'] == true,
      'write': r['permissions']?['push'] == true && r['archived'] != true,
    });
  }

  @override
  Future<List<Collaborator>> people() async {
    final rows = <Collaborator>[];
    for (var page = 1; page <= 100; page++) {
      final list = await _call('/collaborators?per_page=100&page=$page');
      check(list is List);
      for (final m in list) {
        rows.add(Collaborator({...person(m).json, 'role': m['role_name']}));
      }
      if (list.length < 100) return rows;
    }
    throw AppError('Too many collaborators.');
  }

  @override
  Future<void> invite(String login, int repoId) async {
    final info = await this.info();
    check(info.id == repoId && info.admin && info.write, 'Only repository admins can invite members.');
    checkGitHubLogin(login);
    final existing = await _call('/collaborators/$login/permission', missing: true);
    check(existing == null || existing['permission'] == 'none', 'This user already has repository access. Their role was not changed.');
    await _call('/collaborators/$login', method: 'PUT', body: {'permission': 'push'});
  }

  @override
  Future<String> head() async {
    final r = await _call('/git/ref/heads/daypick-sync', missing: true);
    if (r == null) return '';
    check(r['ref'] == 'refs/heads/daypick-sync' && r['object']['type'] == 'commit' && isSha(r['object']['sha']));
    return r['object']['sha'];
  }

  @override
  Future<Uint8List> read(String rev) async {
    check(isSha(rev));
    final c = await _call('/git/commits/$rev');
    check(c['sha'] == rev && isSha(c['tree']['sha']));
    final tree = await _call('/git/trees/${c['tree']['sha']}');
    final entries = tree['tree'] as List;
    check(
      tree['truncated'] != true &&
          entries.length == 1 &&
          entries[0]['path'] == 'daypick.enc' &&
          entries[0]['mode'] == '100644' &&
          entries[0]['type'] == 'blob' &&
          isSha(entries[0]['sha']) &&
          entries[0]['size'] is int &&
          entries[0]['size'] <= 33554432,
      'The sync branch contains other files or doesn’t match the expected format. The operation was stopped.',
    );
    final f = entries[0];
    final blob = await _call('/git/blobs/${f['sha']}');
    check(blob['encoding'] == 'base64' && blob['sha'] == f['sha']);
    final bytes = base64.decode((blob['content'] as String).replaceAll(RegExp(r'\s'), ''));
    check(bytes.length == f['size']);
    return Uint8List.fromList(bytes);
  }

  @override
  Future<String> stage(Uint8List bytes, String? parent) async {
    check((parent == null || parent.isEmpty || isSha(parent)) && bytes.length > 4 && utf8.decode(bytes.sublist(0, 4)) == 'DPK1');
    final blob = await _call('/git/blobs', method: 'POST', body: {'encoding': 'base64', 'content': base64.encode(bytes)});
    check(isSha(blob['sha']));
    final tree = await _call('/git/trees', method: 'POST', body: {
      'tree': [
        {'mode': '100644', 'type': 'blob', 'path': 'daypick.enc', 'sha': blob['sha']}
      ]
    });
    check(isSha(tree['sha']));
    const actor = {'name': 'Daypick', 'email': 'sync@daypick.invalid'};
    final c = await _call('/git/commits', method: 'POST', body: {
      'message': 'Encrypted snapshot',
      'tree': tree['sha'],
      'parents': (parent == null || parent.isEmpty) ? [] : [parent],
      'author': actor,
      'committer': actor,
    });
    check(isSha(c['sha']));
    return c['sha'];
  }

  @override
  Future<void> publish(String next, String base) async {
    check(isSha(next) && (await head()) == base, 'The repository has changed. Sync again.');
    // Only advance the encrypted branch. A racing sibling commit cannot be fast-forwarded.
    if (base.isEmpty) {
      await _call('/git/refs', method: 'POST', body: {'ref': 'refs/heads/daypick-sync', 'sha': next});
    } else {
      await _call('/git/refs/heads/daypick-sync', method: 'PATCH', body: {'sha': next, 'force': false});
    }
  }
}
