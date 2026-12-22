// In-memory stand-ins for the data layer, so use cases can be tested without disk, GitHub or the
// slow key derivation.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui';

import 'package:daypick/app/use_cases.dart';
import 'package:daypick/core/errors.dart';
import 'package:daypick/core/json.dart';
import 'package:daypick/data/remote/encrypted_story_store.dart';
import 'package:daypick/data/remote/git_repository.dart';
import 'package:daypick/domain/entities/github.dart';
import 'package:daypick/domain/entities/language.dart';
import 'package:daypick/domain/entities/notice.dart';
import 'package:daypick/domain/entities/task.dart';
import 'package:daypick/domain/repositories/device_services.dart';
import 'package:daypick/domain/repositories/envelope_cipher.dart';
import 'package:daypick/domain/repositories/github_gateway.dart';
import 'package:daypick/domain/repositories/languages.dart';
import 'package:daypick/domain/repositories/notifications.dart';
import 'package:daypick/domain/repositories/workspace_store.dart';
import 'package:daypick/domain/usecases/languages/languages.dart';
import 'package:daypick/domain/usecases/notifications/server_connection.dart';
import 'package:daypick/presentation/controllers/language_controller.dart';
import 'package:daypick/presentation/controllers/notifications_controller.dart';
import 'package:daypick/presentation/controllers/workspace_controller.dart';

class MemoryStore implements WorkspaceStore {
  MemoryStore([this.saved]);
  Json? saved;
  int saves = 0;
  bool fail = false;

  @override
  Future<Json?> load() async => saved == null ? null : deepCopy(saved) as Json;

  @override
  Future<void> save(Json workspace) async {
    if (fail) throw AppError(Problem.saveFailedCheckDiskSpaceAnd);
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
    check(record['pass'] == passphrase, Problem.thePassphraseIsIncorrectOrThe);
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
    check(branchHead == base, Problem.theRepositoryHasChangedSyncAgain);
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
    check(token != null && token.isNotEmpty, Problem.signInToGithubFirst);
    return FakeAccount(this);
  }
}

class NoBackupFiles implements BackupFiles {
  @override
  Future<bool> save(String suggestedName, Uint8List bytes) async => false;

  @override
  Future<Uint8List?> open() async => null;
}

class MemoryLanguageStore implements LanguageStore {
  LanguageSettings settings = const LanguageSettings();
  final packs = <String, LanguagePack>{};

  @override
  Future<LanguageSettings> loadSettings() async => settings;

  @override
  Future<void> saveSettings(LanguageSettings s) async => settings = s;

  @override
  Future<List<LanguagePack>> loadPacks() async => packs.values.toList();

  @override
  Future<void> savePack(LanguagePack pack) async => packs[pack.code] = pack;
}

/// A TMS with one published release. [release] 0 means nothing is published.
class FakeTms implements LanguageSource {
  int release = 0;
  bool offline = false;
  final names = {'en': 'English', 'vi': 'Tiếng Việt'};
  Map<String, Map<String, String>> texts = {};
  final downloads = <String>[];

  @override
  Future<LanguageRelease?> latest() async {
    check(!offline, Problem.languageDownloadFailed);
    return release == 0 ? null : LanguageRelease(release, [for (final code in texts.keys) LanguageOffer(code, names[code]!)]);
  }

  @override
  Future<LanguagePack> download(LanguageRelease release, LanguageOffer offer) async {
    check(!offline, Problem.languageDownloadFailed);
    downloads.add('${offer.code}#${release.number}');
    return LanguagePack(offer.code, release.number, Map.of(texts[offer.code]!));
  }
}

Future<LanguageController> languages({MemoryLanguageStore? store, FakeTms? tms, Locale system = const Locale('en'), int bundledRelease = 0}) async =>
    LanguageController(await Languages.open(store ?? MemoryLanguageStore(), tms ?? FakeTms(), bundledRelease: bundledRelease), systemLocale: system);

class MemoryLoginStore implements ServerLoginStore {
  ServerLogin? login;

  @override
  Future<ServerLogin?> load() async => login;

  @override
  Future<void> save(ServerLogin? login) async => this.login = login;
}

class FakeLinks implements LinkLauncher {
  final opened = <Uri>[];

  @override
  Future<void> open(Uri uri) async => opened.add(uri);
}

/// A server that knows one person, with the access code 'let-me-in'.
class FakeNotificationServer implements NotificationServer {
  bool admin = true;
  bool offline = false;
  final notices = <Notice>[];
  final setups = <SourceKind, SourceSetup>{};
  final accounts = <SourceKind, String>{};
  final languages = <String>[];
  var _changes = StreamController<int>();
  String _code = '';

  NotificationServer signIn(ServerLogin login) {
    _code = login.code;
    return this;
  }

  int get _unread => notices.where((n) => n.unread).length;

  /// Something new arrives and connected apps hear about it.
  void add(Notice n) {
    notices.insert(0, n);
    _changes.add(_unread);
  }

  void drop() {
    offline = true;
    _changes.close();
  }

  void _check() {
    check(!offline, Problem.notificationServerUnreachable);
    check(_code == 'let-me-in', Problem.notificationCodeRejected);
  }

  @override
  Future<ServerUser> me() async {
    _check();
    return ServerUser('An', admin: admin);
  }

  @override
  Stream<int> changes() {
    _changes = StreamController<int>()..add(_unread);
    return _changes.stream;
  }

  @override
  Future<NoticePage> list({required String language, bool unreadOnly = false, int limit = 30, String? before}) async {
    _check();
    languages.add(language);
    final all = notices.where((n) => (!unreadOnly || n.unread) && (before == null || n.id < int.parse(before))).toList();
    final page = all.take(limit).toList();
    return NoticePage(page, all.length > limit ? '${page.last.id}' : null);
  }

  void _read(bool Function(Notice) which) {
    for (var i = 0; i < notices.length; i++) {
      if (which(notices[i])) notices[i] = notices[i].asRead();
    }
    _changes.add(_unread);
  }

  @override
  Future<void> markRead(int id) async => _read((n) => n.id == id);

  @override
  Future<void> markAllRead(int upTo) async => _read((n) => n.id <= upTo);

  @override
  Future<List<SourceStatus>> sources() async {
    _check();
    return [
      for (final k in SourceKind.values)
        SourceStatus(k, connected: setups[k] != null, failing: false, account: accounts[k] ?? '', setup: admin ? setups[k] : null),
    ];
  }

  @override
  Future<List<SourceOption>> options(SourceKind kind, SourceSetup setup) async {
    check(setup.secret == 'right', Problem.sourceSignInFailed);
    return const [SourceOption('1', 'Product A'), SourceOption('2', 'Product B')];
  }

  @override
  Future<void> saveSource(SourceKind kind, SourceSetup setup) async => setups[kind] = setup;

  @override
  Future<void> removeSource(SourceKind kind) async => setups.remove(kind);

  @override
  Future<void> linkAccount(SourceKind kind, String account, String password) async => accounts[kind] = account;

  @override
  Future<void> unlinkAccount(SourceKind kind) async => accounts.remove(kind);
}

Future<WorkspaceController> workspace(UseCases u, LanguageController lang, {FakeNotificationServer? server, LinkLauncher? links}) async {
  final connection = await ServerConnection.open(MemoryLoginStore(), (server ?? FakeNotificationServer()).signIn);
  return WorkspaceController(u, lang, NotificationsController(connection, links ?? FakeLinks(), lang));
}
