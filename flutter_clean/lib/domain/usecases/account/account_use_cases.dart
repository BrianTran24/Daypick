import '../../../core/errors.dart';
import '../../entities/github.dart';
import '../../entities/story_line.dart';
import '../../repositories/github_gateway.dart';
import '../../rules/github_names.dart';
import '../../rules/story_rules.dart';
import '../../session/repository_access.dart';
import '../../session/workspace_session.dart';

/// GitHub device-flow sign-in: [start] shows a code, [poll] waits for the user to approve it.
class GitHubSignIn {
  GitHubSignIn(this._session, this._github);
  final WorkspaceSession _session;
  final GitHubGateway _github;
  DeviceSignIn? _flow;

  Future<DeviceCode> start() => _session.run((d) async {
        _flow = _github.deviceSignIn();
        return _flow!.start();
      });

  /// Returns how long to wait before polling again, or null once signed in.
  Future<Duration?> poll() => _session.run((d) async {
        check(_flow != null);
        final result = await _flow!.poll();
        if (result.token == null) return result.wait;
        _flow = null;
        final who = await _github.account(result.token).me();
        final user = d.user;
        check(user == null || user.id == who.id, 'The account doesn’t match. Sign out of the original account first.');
        d.workspace.account = {'token': result.token, 'user': who.json};
        d.commit();
        return null;
      });

  Future<void> cancel() => _session.run((d) async {
        _flow = null;
      });
}

/// Signs out and removes repository connections and shared stories from this computer. Private
/// local stories are kept.
class SignOut {
  SignOut(this._session);
  final WorkspaceSession _session;

  Future<void> call() => _session.run((d) async {
        final w = d.workspace;
        final links = w.links;
        check(!links.any((k) => k.dirty), 'There are unsynced changes. Sync first, or disconnect to keep a local copy.');
        var kept = [for (final l in w.lines) if (!links.any((k) => k.id == l.storyId)) l.json];
        if (kept.isEmpty) kept = [newLine('My Story').json];
        w.rawLines = kept;
        w.repos = [];
        w.links = [];
        w.account = null;
        w.selected = StoryLine(kept.first).id;
        d.commit();
      });
}

class ListInvitations {
  ListInvitations(this._session, this._access);
  final WorkspaceSession _session;
  final RepositoryAccess _access;

  Future<List<Invitation>> call() => _session.run((d) => _access.account(d).invitations());
}

class AnswerInvitation {
  AnswerInvitation(this._session, this._access);
  final WorkspaceSession _session;
  final RepositoryAccess _access;

  Future<void> call(Invitation invitation, {required bool accept}) => _session.run((d) =>
      _access.account(d).answerInvitation(invitation.id, repoName(invitation.repo), accept: accept));
}

/// Creates a private repository under the user's account. Returns its owner/name.
class CreateRepository {
  CreateRepository(this._session, this._access);
  final WorkspaceSession _session;
  final RepositoryAccess _access;

  Future<String> call(String name) => _session.run((d) => _access.account(d).createRepository(name.trim()));
}
