import 'dart:async';

import '../../core/json.dart';
import '../entities/snapshot.dart';
import '../entities/workspace.dart';
import '../repositories/workspace_store.dart';
import '../rules/seed.dart';
import '../rules/validation.dart';
import 'workspace_draft.dart';

/// Owns the live workspace. Every use case runs through [run], one at a time, against a copy of
/// the workspace. A copy marked for commit is validated and saved before it replaces the live one,
/// so a failed action never leaves half-applied changes behind.
class WorkspaceSession {
  WorkspaceSession(this._store, Json? saved) : _state = saved ?? seedWorkspace(), isNew = saved == null;

  final WorkspaceStore _store;
  Json _state;

  /// True when there was no saved workspace and the starting workspace was created.
  final bool isNew;
  Future<void> _queue = Future.value();

  // Synchronous, so listeners see a commit before the use case that made it returns.
  final _changes = StreamController<WorkspaceSnapshot>.broadcast(sync: true);
  final _edited = StreamController<String>.broadcast(sync: true);

  /// What the UI may see of the workspace now.
  WorkspaceSnapshot get snapshot => WorkspaceSnapshot.of(Workspace(_state));

  /// Every committed change.
  Stream<WorkspaceSnapshot> get changes => _changes.stream;

  /// The id of each shared story that was edited locally and needs syncing.
  Stream<String> get editedStories => _edited.stream;

  /// Saves the workspace as it is (used for the starting workspace on first launch).
  Future<void> persist() => _store.save(_state);

  Future<T> run<T>(Future<T> Function(WorkspaceDraft draft) action) {
    final op = _queue.then((_) => _perform(action));
    _queue = op.then((_) {}, onError: (_) {});
    return op;
  }

  Future<T> _perform<T>(Future<T> Function(WorkspaceDraft draft) action) async {
    final draft = WorkspaceDraft(Workspace(deepCopy(_state) as Json));
    final result = await action(draft);
    if (draft.committed) {
      validate(draft.workspace.json['lines']);
      await _store.save(draft.workspace.json);
      _state = draft.workspace.json;
      _changes.add(snapshot);
      final edited = draft.editedStory;
      if (edited != null) _edited.add(edited);
    }
    return result;
  }

  Future<void> dispose() async {
    await _changes.close();
    await _edited.close();
  }
}
