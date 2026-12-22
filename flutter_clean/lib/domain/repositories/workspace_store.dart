import '../../core/json.dart';

/// Where the workspace is kept on this computer.
abstract interface class WorkspaceStore {
  /// The saved workspace, or null on first launch.
  Future<Json?> load();
  Future<void> save(Json workspace);
}
