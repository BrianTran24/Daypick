import '../../core/errors.dart';
import '../entities/story_line.dart';
import '../entities/task.dart';
import '../entities/workspace.dart';
import '../rules/github_names.dart';

/// A private copy of the workspace that one use case changes. Nothing is saved unless the use case
/// calls [commit] or [commitEdit].
class WorkspaceDraft {
  WorkspaceDraft(this.workspace);

  final Workspace workspace;
  bool _committed = false;
  String? _edited;

  bool get committed => _committed;

  /// The shared story that this change made dirty, if any.
  String? get editedStory => _edited;

  Member? get user => workspace.user;

  /// Saves the draft when the use case finishes.
  void commit() => _committed = true;

  /// Saves the draft and marks the story of [line] for syncing if it is shared.
  void commitEdit(StoryLine line) {
    final link = workspace.link(line.storyId);
    if (link != null) {
      link.dirty = true;
      _edited = link.id;
    }
    commit();
  }

  /// The line with [id], or the selected line when [id] is null.
  StoryLine line([String? id]) {
    final l = workspace.line(id ?? workspace.selected);
    check(l != null, 'The main line doesn’t exist. Choose again.');
    return l!;
  }

  /// Every main line of the story [line] belongs to.
  List<StoryLine> storyOf(StoryLine line) => [for (final a in workspace.lines) if (a.storyId == line.storyId) a];

  /// The connected repository named [input], normalized; null when it isn't connected.
  RepoConnection? connection(String? input) => input == null ? null : workspace.repo(repoName(input));
}
