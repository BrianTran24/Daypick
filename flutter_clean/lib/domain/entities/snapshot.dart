import '../../core/json.dart';
import 'story_line.dart';
import 'task.dart';
import 'workspace.dart';

/// The part of the workspace the UI may see: no GitHub token and no passphrases.
class WorkspaceSnapshot {
  WorkspaceSnapshot._(this.lines, this.selected, this.dark, this.user, this.repos, this.links);

  factory WorkspaceSnapshot.of(Workspace w) => WorkspaceSnapshot._(
        w.lines,
        w.selected,
        w.dark,
        w.user,
        [
          for (final r in w.repos)
            RepoConnection(<String, dynamic>{for (final e in r.json.entries) if (e.key != 'pass') e.key: e.value})
        ],
        [
          for (final k in w.links)
            StoryLink(<String, dynamic>{'id': k.json['id'], 'repo': k.json['repo'], 'dirty': k.json['dirty'], 'last': k.json['last']})
        ],
      );

  final List<StoryLine> lines;
  final String selected;
  final bool dark;
  final Member? user;
  final List<RepoConnection> repos;

  /// Shared stories without their merge base.
  final List<StoryLink> links;

  List<Json> get rawLines => [for (final l in lines) l.json];

  RepoConnection? repo(String? name) {
    for (final r in repos) {
      if (r.name == name) return r;
    }
    return null;
  }

  StoryLink? link(dynamic storyId) {
    for (final k in links) {
      if (k.id == storyId) return k;
    }
    return null;
  }
}
