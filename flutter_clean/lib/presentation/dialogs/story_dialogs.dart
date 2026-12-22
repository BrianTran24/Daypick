// Creating stories, main lines and branches, and switching stories.
import 'package:flutter/material.dart';

import '../controllers/workspace_controller.dart';
import '../widgets/common.dart';
import 'panel.dart';
import 'repository_dialogs.dart';

enum NameKind { story, mainLine, branch }

/// Asks for a name and creates a story, a main line or a branch ([parentTaskId] starts the branch
/// from a main-line task).
Future<void> namesForm(BuildContext context, WorkspaceController c,
    {required NameKind kind, required String title, String? parentTaskId}) {
  return formPanel(
    context,
    c,
    title: title,
    fields: [FieldSpec('name', c.t.name, maxLength: 100)],
    submit: c.t.create,
    onSubmit: (v, panel) async {
      final name = v['name']!;
      String? branch;
      switch (kind) {
        case NameKind.story:
          await c.createStory(name);
        case NameKind.mainLine:
          await c.createMainLine(name);
        case NameKind.branch:
          branch = await c.createBranch(name, parentTaskId: parentTaskId);
      }
      panel.close();
      c.showBranch(branch ?? 'main');
    },
  );
}

Future<void> storiesPanel(BuildContext context, WorkspaceController c) {
  final all = c.stories;
  return showPanel(
    context,
    c,
    title: c.t.switchStory,
    body: (ctx, panel, rebuild) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final l in all)
        ActionRow(
          l.name,
          desc: c.state.link(l.storyId) != null ? c.t.shared(c.state.link(l.storyId)!.repo) : c.t.localStory,
          onTap: () async {
            panel.close();
            await c.changeLine(l.id);
          },
        ),
      ActionRow(c.t.newLocalStory, icon: Icons.add, onTap: () {
        panel.close();
        namesForm(context, c, kind: NameKind.story, title: c.t.newStory);
      }),
      ActionRow(c.t.linkRepository, icon: Icons.link, onTap: () {
        panel.close();
        reposPanel(context, c);
      }),
    ]),
  );
}
