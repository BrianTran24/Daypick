import '../../core/errors.dart';
import '../entities/workspace.dart';
import '../repositories/github_gateway.dart';
import 'workspace_draft.dart';

/// Opens GitHub as the workspace's account and checks a connected repository before it is used.
class RepositoryAccess {
  RepositoryAccess(this._github);
  final GitHubGateway _github;

  GitHubAccount account(WorkspaceDraft draft) => _github.account(draft.workspace.token);

  /// Checks that [connection] is still the same repository, connected by the signed-in account,
  /// refreshes its permissions in the draft and returns it.
  Future<RemoteRepository> verify(WorkspaceDraft draft, RepoConnection? connection) async {
    check(connection != null, 'Connect a repository first.');
    final repo = account(draft).repository(connection!.name);
    final info = await repo.info();
    check(info.id == connection.id && connection.owner == draft.user?.id,
        'The repository or account has changed. The operation was stopped.');
    connection.json.addAll(info.json);
    return repo;
  }
}
