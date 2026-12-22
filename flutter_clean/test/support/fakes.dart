// In-memory stand-ins for the data layer, so use cases can be tested without disk, GitHub or the
// slow key derivation.
import 'dart:convert';
import 'dart:typed_data';

import 'package:daypick/core/errors.dart';
import 'package:daypick/core/json.dart';
import 'package:daypick/data/remote/encrypted_story_store.dart';
import 'package:daypick/data/remote/git_repository.dart';
import 'package:daypick/domain/entities/github.dart';
import 'package:daypick/domain/entities/task.dart';
import 'package:daypick/domain/repositories/envelope_cipher.dart';
import 'package:daypick/domain/repositories/github_gateway.dart';
import 'package:daypick/domain/repositories/workspace_store.dart';

class MemoryStore implements WorkspaceStore {
  MemoryStore([this.saved]);
  Json? saved;
  int saves = 0;
  bool fail = false;

  @override
  Future<Json?> load() async => saved == null ? null : deepCopy(saved) as Json;

  @override
  Future<void> save(Json workspace) async {
    if (fail) throw AppError('Save failed. Check disk space and write permissions.');
    saves++;
    saved = deepCopy(jsonDecode(jsonEncode(workspace))) as Json;
  }
}

/// Keeps the DPK1 header so the git checks pass, but stores the payload as plain JSON.
class FastCipher implements EnvelopeCipher {
  @override
  Future<Uint8List> seal(dynamic payload, String passphrase) async =>
      Uint8List.fromList([...utf8.encode('DPK1'), ...utf8.encode(jsonEncode({'pass': passphrase, 'repos': payload}))]);

  @override
  Future<dynamic> open(Uint8List bytes, String passphrase) async {
    final record = decodeJson(utf8.decode(bytes.sublist(4)));
    check(record['pass'] == passphrase, 'The passphrase is incorrect or the encrypted file is damaged. Nothing was changed.');
    return record['repos'];
  }
}

/// A repository on a fake GitHub, with an in-memory sync branch.
class FakeRepository implements RemoteRepository, SyncBranch {
  FakeRepository(this.name, this.cipher, {this.id = 42, this.write = true, this.admin = true});

  @override
  final String name;
  final EnvelopeCipher cipher;
  final int id;
  bool write;
  final bool admin;
  final commits = <String, Uint8List>{};
  String branchHead = '';
  List<Collaborator> collaborators = [
    Collaborator({'id': 7, 'login': 'alex', 'role': 'admin'}),
    Collaborator({'id': 8, 'login': 'sam', 'role': 'write'}),
  ];
  var _next = 0;

  @override
  Future<RepositoryInfo> info() async =>
      RepositoryInfo({'name': name, 'id': id, 'private': true, 'admin': admin, 'write': write});

  @override
  Future<List<Collaborator>> people() async => collaborators;

  @override
  Future<void> invite(String login, int repoId) async {}

  @override
  SharedStoryStore stories(String? passphrase) => EncryptedStoryStore(this, cipher, passphrase);

  @override
  Future<String> head() async => branchHead;

  @override
  Future<Uint8List> read(String rev) async => commits[rev]!;

  @override
  Future<String> stage(Uint8List bytes, String? parent) async {
    final sha = (++_next).toRadixString(16).padLeft(40, '0');
    commits[sha] = bytes;
    return sha;
  }

  @override
  Future<void> publish(String next, String base) async {
    check(branchHead == base, 'The repository has changed. Sync again.');
    branchHead = next;
  }
}

class FakeAccount implements GitHubAccount {
  FakeAccount(this.gateway);
  final FakeGitHub gateway;

  @override
  Future<Member> me() async => gateway.user;

  @override
  Future<List<Invitation>> invitations() async => [];

  @override
  Future<void> answerInvitation(int id, String? repo, {required bool accept}) async {}

  @override
  Future<String> createRepository(String name) async => 'alex/$name';

  @override
  RemoteRepository repository(String name) => gateway.repos[name]!;
}

class FakeSignIn implements DeviceSignIn {
  var polls = 0;
  @override
  Future<DeviceCode> start() async => const DeviceCode('ABCD-1234', Duration(seconds: 5));

  @override
  Future<SignInPoll> poll() async =>
      ++polls < 2 ? const SignInPoll.wait(Duration(seconds: 5)) : const SignInPoll.granted('token-1');
}

class FakeGitHub implements GitHubGateway {
  FakeGitHub(this.repos);
  final Map<String, FakeRepository> repos;
  Member user = Member({'id': 7, 'login': 'alex'});

  @override
  DeviceSignIn deviceSignIn() => FakeSignIn();

  @override
  GitHubAccount account(String? token) {
    check(token != null && token.isNotEmpty, 'Sign in to GitHub first.');
    return FakeAccount(this);
  }
}
