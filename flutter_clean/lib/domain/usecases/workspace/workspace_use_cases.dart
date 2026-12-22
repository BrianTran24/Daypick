import '../../../core/errors.dart';
import '../../entities/story_line.dart';
import '../../rules/story_rules.dart';
import '../../session/workspace_session.dart';

/// Switches between light and dark appearance.
class ToggleTheme {
  ToggleTheme(this._session);
  final WorkspaceSession _session;

  Future<void> call() => _session.run((d) async {
        d.workspace.dark = !d.workspace.dark;
        d.commit();
      });
}

/// Selects the main line shown on the board.
class SelectLine {
  SelectLine(this._session);
  final WorkspaceSession _session;

  Future<void> call(String lineId) => _session.run((d) async {
        d.workspace.selected = d.line(lineId).id;
        d.commit();
      });
}

/// Creates a new local story and selects it.
class CreateStory {
  CreateStory(this._session);
  final WorkspaceSession _session;

  Future<void> call(String name) => _session.run((d) async {
        d.line(); // the current selection must still exist
        final l = newLine(name.trim());
        d.workspace.rawLines.add(l.json);
        d.workspace.selected = l.id;
        d.commit();
      });
}

/// Adds another main line to the story of the selected line, and selects it.
class CreateMainLine {
  CreateMainLine(this._session);
  final WorkspaceSession _session;

  Future<void> call(String name) => _session.run((d) async {
        final l = d.line();
        final trimmed = name.trim();
        check(!d.storyOf(l).any((a) => (a.lineName ?? StoryLine.defaultLineName) == trimmed),
            Problem.theMainLineNameAlreadyExists);
        final a = newLine(l.name, l.storyId, trimmed);
        if (l.nameChangedAt != null) a.json['nameChangedAt'] = l.nameChangedAt;
        d.workspace.rawLines.add(a.json);
        d.workspace.selected = a.id;
        d.commitEdit(l);
      });
}
