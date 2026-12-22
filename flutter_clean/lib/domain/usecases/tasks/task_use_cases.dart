import '../../../core/errors.dart';
import '../../entities/story_line.dart';
import '../../entities/task.dart';
import '../../rules/github_names.dart';
import '../../rules/story_rules.dart';
import '../../session/repository_access.dart';
import '../../session/workspace_draft.dart';
import '../../session/workspace_session.dart';

/// Creates a branch on the selected line, optionally from a main-line task. Returns its id.
class CreateBranch {
  CreateBranch(this._session);
  final WorkspaceSession _session;

  Future<String> call(String name, {String? parentTaskId}) => _session.run((d) async {
        final l = d.line();
        final b = fork(l, name.trim(), d.user, parentTaskId);
        d.commitEdit(l);
        return b.id;
      });
}

Branch _branch(StoryLine l, String branchId) {
  final b = l.branch(branchId);
  check(b != null, 'The branch doesn’t exist.');
  return b!;
}

Task? _editableTask(Branch b, String? taskId) {
  if (taskId == null) return null;
  final t = b.task(taskId);
  check(t != null && !b.inherits(t.id), 'This task can’t be edited.');
  return t;
}

/// The fields of a task to change. Only the fields that are set are applied; for [tags] and the
/// assignees, [clear] removes them.
class TaskPatch {
  TaskPatch({
    this.title,
    this.notes,
    this.day,
    this.due,
    this.status,
    this.priority,
    this.tags,
    this.assignees,
  });

  /// A move to another list.
  TaskPatch.move(int this.status)
      : title = null,
        notes = null,
        day = null,
        due = null,
        priority = null,
        tags = null,
        assignees = null;

  final String? title, notes, day;
  final int? due, status, priority;

  /// The new tags; an empty list removes them.
  final List<Tag>? tags;

  /// The new assignees, main assignee first; null leaves them unchanged, empty removes them.
  final List<Member>? assignees;

  Map<String, dynamic> toFields() => {
        if (title != null) 'title': title,
        if (notes != null) 'notes': notes,
        if (day != null) 'day': day,
        if (due != null) 'due': due,
        if (status != null) 'status': status,
        if (priority != null) 'priority': priority,
        if (tags != null) 'tags': tags!.isEmpty ? null : [for (final t in tags!) t.json],
      };
}

/// Adds a task ([taskId] null) or changes one. Assignees are checked against the repository's
/// current collaborators.
class SaveTask {
  SaveTask(this._session, this._access);
  final WorkspaceSession _session;
  final RepositoryAccess _access;

  Future<void> call({required String lineId, required String branchId, String? taskId, required TaskPatch patch}) =>
      _session.run((d) async {
        final l = d.line(lineId);
        final b = _branch(l, branchId);
        final t = _editableTask(b, taskId);
        final fields = patch.toFields();
        if (patch.assignees != null) await _setAssignees(d, l, patch.assignees!, fields);
        if (identical(editTask(l, b, t, fields, d.user).json, t?.json)) return; // nothing changed
        d.commitEdit(l);
      });

  Future<void> _setAssignees(WorkspaceDraft d, StoryLine l, List<Member> chosen, Map<String, dynamic> fields) async {
    final link = d.workspace.link(l.storyId);
    check(link != null);
    final repo = await _access.verify(d, d.workspace.repo(link!.repo));
    final people = await repo.people();
    check(chosen.every((c) => people.any((u) => u.id == c.id && u.login == c.login)),
        'The collaborators have changed. Choose again.');
    fields['assignee'] = chosen.isNotEmpty ? person(chosen.first.json).json : null;
    fields['additionalAssignees'] = chosen.length > 1 ? [for (final c in chosen.skip(1)) person(c.json).json] : null;
  }
}

/// Deletes a task.
class DeleteTask {
  DeleteTask(this._session);
  final WorkspaceSession _session;

  Future<void> call({required String lineId, required String branchId, required String taskId}) =>
      _session.run((d) async {
        final l = d.line(lineId);
        final b = _branch(l, branchId);
        final t = _editableTask(b, taskId)!;
        removeTask(l, b, t, d.user);
        d.commitEdit(l);
      });
}
