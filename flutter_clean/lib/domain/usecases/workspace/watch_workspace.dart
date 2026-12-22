import '../../entities/snapshot.dart';
import '../../session/workspace_session.dart';

/// The workspace as the UI may see it, and its changes.
class WatchWorkspace {
  WatchWorkspace(this._session);
  final WorkspaceSession _session;

  WorkspaceSnapshot get current => _session.snapshot;
  Stream<WorkspaceSnapshot> get changes => _session.changes;

  /// Shared stories edited on this computer that need syncing.
  Stream<String> get editedStories => _session.editedStories;
}
