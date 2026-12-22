import '../../core/json.dart';
import '../entities/catalog.dart';
import '../entities/github.dart';
import '../entities/task.dart';

/// Entry point to GitHub.
abstract interface class GitHubGateway {
  /// Starts a new device-flow sign-in.
  DeviceSignIn deviceSignIn();

  /// The API as the account that owns [token]. Throws when there is no token.
  GitHubAccount account(String? token);
}

/// One device-flow sign-in (github.com/login/device).
abstract interface class DeviceSignIn {
  Future<DeviceCode> start();
  Future<SignInPoll> poll();
}

abstract interface class GitHubAccount {
  Future<Member> me();
  Future<List<Invitation>> invitations();
  Future<void> answerInvitation(int id, String? repo, {required bool accept});

  /// Creates a private repository with a README and returns its owner/name.
  Future<String> createRepository(String name);
  RemoteRepository repository(String name);
}

abstract interface class RemoteRepository {
  /// owner/name, lowercase.
  String get name;
  Future<RepositoryInfo> info();
  Future<List<Collaborator>> people();

  /// Invites [login] with write access. Only for admins of repository [repoId].
  Future<void> invite(String login, int repoId);

  /// The encrypted stories on the repository's sync branch, opened with [passphrase].
  SharedStoryStore stories(String? passphrase);
}

/// The encrypted story catalog and story snapshots stored in a repository.
abstract interface class SharedStoryStore {
  /// True when nothing has been published to the repository yet.
  Future<bool> isEmpty();
  Future<StoryCatalog> catalog();
  Future<List<Json>> readStory(StoryCatalog catalog, String storyId);

  /// Writes [lines] and/or a [signature] as one new snapshot, only if the repository is still at
  /// [catalog]'s head. Returns the new catalog.
  Future<StoryCatalog> write(StoryCatalog catalog, {List<Json>? lines, Signature? signature});
}
