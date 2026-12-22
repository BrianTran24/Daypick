import '../../../core/dates.dart';
import '../../../core/errors.dart';
import '../../../core/json.dart';
import '../../entities/catalog.dart';
import '../../entities/github.dart';
import '../../entities/story_line.dart';
import '../../entities/workspace.dart';
import '../../rules/github_names.dart';
import '../../rules/merge.dart';
import '../../rules/validation.dart';
import '../../session/repository_access.dart';
import '../../session/workspace_session.dart';

/// Connects a repository with its workspace passphrase. For an empty repository the passphrase
/// must be entered twice. Returns the repository's owner/name.
class ConnectRepository {
  ConnectRepository(this._session, this._access);
  final WorkspaceSession _session;
  final RepositoryAccess _access;

  Future<String> call(String repo, String passphrase, String repeat) => _session.run((d) async {
        check(d.connection(repo) == null, 'This repository is already connected.');
        final remote = _access.account(d).repository(repoName(repo));
        final info = await remote.info();
        final catalog = await remote.stories(passphrase).catalog();
        if (catalog.isEmpty) check(passphrase == repeat, 'For an empty repository, enter the same passphrase again.');
        d.workspace.repos = [
          ...d.workspace.repos,
          RepoConnection({...info.json, 'owner': d.user?.id, 'pass': passphrase, 'signatures': catalog.signatures}),
        ];
        d.commit();
        return info.name;
      });
}

/// Forgets a repository. Its stories stay as local copies; nothing is deleted on GitHub.
class DisconnectRepository {
  DisconnectRepository(this._session);
  final WorkspaceSession _session;

  Future<void> call(String repo) => _session.run((d) async {
        final name = repoName(repo);
        check(d.workspace.repo(name) != null);
        d.workspace.links = [for (final k in d.workspace.links) if (k.repo != name) k];
        d.workspace.repos = [for (final r in d.workspace.repos) if (r.name != name) r];
        d.commit();
      });
}

/// Reads the encrypted story catalog of a connected repository.
class LoadCatalog {
  LoadCatalog(this._session, this._access);
  final WorkspaceSession _session;
  final RepositoryAccess _access;

  Future<StoryCatalog> call(String repo) => _session.run((d) async {
        final connection = d.connection(repo);
        final remote = await _access.verify(d, connection);
        final catalog = await remote.stories(connection!.pass).catalog();
        connection.signatures = catalog.signatures;
        d.commit();
        return catalog;
      });
}

/// Adds a story from a repository to this computer and links it. [head] is the catalog revision the
/// user chose from.
class JoinStory {
  JoinStory(this._session, this._access);
  final WorkspaceSession _session;
  final RepositoryAccess _access;

  Future<void> call({required String repo, required String storyId, required String head}) => _session.run((d) async {
        final connection = d.connection(repo);
        final remote = await _access.verify(d, connection);
        final store = remote.stories(connection!.pass);
        final catalog = await store.catalog();
        check(catalog.head == head, 'The repository has been updated. Choose the story again.');
        final w = d.workspace;
        check(w.link(storyId) == null, 'This story is already linked.');
        final storyLines = await store.readStory(catalog, storyId);
        final lines = w.rawLines;
        final match = [for (final a in lines) if (storyIdOf(a) == storyId) a];
        if (match.isNotEmpty) {
          check(same(match, storyLines), 'A local story with the same ID differs from the repository version. Both were kept.');
        } else {
          check(
            !lines.any((a) => storyLines.any((b) => b['id'] == a['id'] || storyIdOf(b) == a['id'] || b['id'] == storyIdOf(a))),
            'Story ID conflict.',
          );
          lines.addAll(storyLines);
        }
        w.selected = storyLines.first['id'] as String;
        _link(w, storyId, connection.name, storyLines);
        connection.signatures = catalog.signatures;
        d.commit();
      });
}

/// Uploads the story of line [lineId], encrypted, and links it to the repository.
class PublishStory {
  PublishStory(this._session, this._access);
  final WorkspaceSession _session;
  final RepositoryAccess _access;

  Future<void> call({required String repo, required String lineId, required String head}) => _session.run((d) async {
        final connection = d.connection(repo);
        final remote = await _access.verify(d, connection);
        final store = remote.stories(connection!.pass);
        final catalog = await store.catalog();
        check(catalog.head == head, 'The repository has been updated. Choose the story again.');
        final l = d.line(lineId);
        final w = d.workspace;
        check(w.link(l.storyId) == null, 'This story is already linked.');
        check(connection.write && !catalog.contains(l.storyId), 'The repository isn’t writable, or the story ID is duplicated.');
        final storyLines = [for (final a in d.storyOf(l)) a.json];
        await store.write(catalog, lines: storyLines);
        _link(w, l.storyId, connection.name, storyLines);
        connection.signatures = catalog.signatures;
        d.commit();
      });
}

void _link(Workspace w, String storyId, String repo, List<Json> lines) {
  w.links = [
    ...w.links,
    StoryLink({'id': storyId, 'repo': repo, 'base': deepCopy(lines), 'dirty': false, 'last': nowMs()}),
  ];
}

/// Merges the local and remote copies of a shared story (three-way, against the last synced copy)
/// and uploads the result when it differs from the repository.
class SyncStory {
  SyncStory(this._session, this._access);
  final WorkspaceSession _session;
  final RepositoryAccess _access;

  Future<void> call({required String storyId, required String repo}) => _session.run((d) async {
        final w = d.workspace;
        final link = w.link(storyId);
        check(link != null && link.repo == repoName(repo), 'The link has changed. Choose again.');
        final connection = d.connection(repo);
        final remote = await _access.verify(d, connection);
        final store = remote.stories(connection!.pass);

        final lines = w.rawLines;
        final local = [for (final a in lines) if (storyIdOf(a) == storyId) a];
        check(local.isNotEmpty, 'The main line doesn’t exist. Choose again.');
        final others = [for (final a in lines) if (storyIdOf(a) != storyId) a];

        final catalog = await store.catalog();
        final theirs = await store.readStory(catalog, storyId);
        final merged = mergeStory(link!.base, local, theirs).cast<Json>();
        check(merged.every((line) => storyIdOf(line) == storyId));
        check(
          merged.every((line) => line['name'] == theirs[0]['name'] && line['nameChangedAt'] == theirs[0]['nameChangedAt']),
          'The shared story name has changed. Check it on your Mac, then sync again.',
        );
        validate([...others, ...merged]);
        if (!same(theirs, merged)) {
          check(connection.write, 'This account doesn’t have write access. Your local changes were kept.');
          await store.write(catalog, lines: merged);
        }

        // The story keeps its place among the other stories.
        final at = lines.indexOf(local.first);
        others.insertAll(at < others.length ? at : others.length, merged);
        w.rawLines = others;
        if (!others.any((a) => a['id'] == w.selected)) w.selected = merged.first['id'] as String;
        connection.signatures = catalog.signatures;
        link.json.addAll({'base': deepCopy(merged), 'last': nowMs(), 'dirty': false});
        d.commit();
      });
}

/// Lists a repository's collaborators and refreshes the signatures stored with it.
class ListCollaborators {
  ListCollaborators(this._session, this._access);
  final WorkspaceSession _session;
  final RepositoryAccess _access;

  Future<List<Collaborator>> call(String repo) => _session.run((d) async {
        final connection = d.connection(repo);
        final remote = await _access.verify(d, connection);
        final people = await remote.people();
        final store = remote.stories(connection!.pass);
        if (!await store.isEmpty()) connection.signatures = (await store.catalog()).signatures;
        d.commit();
        return people;
      });
}

/// Invites a GitHub user to a repository with write access (admins only).
class InviteCollaborator {
  InviteCollaborator(this._session, this._access);
  final WorkspaceSession _session;
  final RepositoryAccess _access;

  Future<void> call({required String repo, required String login}) => _session.run((d) async {
        final connection = d.connection(repo);
        final remote = await _access.verify(d, connection);
        await remote.invite(login.trim(), connection!.id);
      });
}

/// Saves the user's display name in the repository catalog, encrypted.
class SaveSignature {
  SaveSignature(this._session, this._access);
  final WorkspaceSession _session;
  final RepositoryAccess _access;

  Future<void> call({required String repo, required String name}) => _session.run((d) async {
        final connection = d.connection(repo);
        final remote = await _access.verify(d, connection);
        check(connection!.write, 'You don’t have write access to the repository.');
        final store = remote.stories(connection.pass);
        final catalog = await store.catalog();
        check(!catalog.isEmpty, 'Publish a story first.');
        final updated = await store.write(catalog, signature: Signature(d.user!.id, name.trim()));
        connection.signatures = updated.signatures;
        d.commit();
      });
}
