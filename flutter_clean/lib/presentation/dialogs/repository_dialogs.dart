// Connecting repositories, choosing a shared story, collaborators and signatures.
import 'package:flutter/material.dart';

import '../../core/errors.dart';
import '../../domain/entities/catalog.dart';
import '../../domain/entities/github.dart';
import '../controllers/workspace_controller.dart';
import '../theme/palette.dart';
import '../widgets/common.dart';
import 'account_dialogs.dart';
import 'panel.dart';

Future<void> reposPanel(BuildContext context, WorkspaceController c) {
  if (c.user == null) return loginPanel(context, c);
  return showPanel(
    context,
    c,
    title: 'Link Repository',
    body: (ctx, panel, rebuild) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final r in c.repos)
        ActionRow(r.name, desc: r.write ? 'Connected' : 'Connected · Read-only', onTap: () {
          panel.close();
          managePanel(context, c, r.name);
        }),
      ActionRow('Connect another repository',
          desc: 'Enter the repository address and workspace passphrase', icon: Icons.link, onTap: () {
        panel.close();
        connectPanel(context, c);
      }),
      ActionRow('Create private repository', desc: 'Created under your GitHub account', icon: Icons.add, onTap: () {
        panel.close();
        _createPanel(context, c);
      }),
      ActionRow('Received Invitations', onTap: () {
        panel.close();
        invitationsPanel(context, c);
      }),
    ]),
  );
}

Future<void> _createPanel(BuildContext context, WorkspaceController c) {
  return formPanel(
    context,
    c,
    title: 'Create private repository',
    fields: const [FieldSpec('name', 'Repository name', initial: 'daypick-data')],
    note: 'This creates a private repository with a README. No stories will be uploaded.',
    submit: 'Create',
    onSubmit: (v, panel) async {
      final name = await c.createRepository(v['name']!);
      panel.close();
      if (context.mounted) await connectPanel(context, c, name);
    },
  );
}

Future<void> connectPanel(BuildContext context, WorkspaceController c, [String repo = '']) {
  return formPanel(
    context,
    c,
    title: 'Connect GitHub Repository',
    fields: [
      FieldSpec('repo', 'Owner / repository', initial: repo, hint: 'owner/repository'),
      const FieldSpec('pass', 'Workspace passphrase', password: true, minLength: 12),
      const FieldSpec('repeat', 'Enter again when setting up for the first time', password: true, required: false),
    ],
    note:
        'For a repository that is already synced, use the same passphrase as on your Mac. For a new repository, set a separate passphrase of at least 12 characters and keep it safe.',
    submit: 'Connect',
    onSubmit: (v, panel) async {
      final name = await c.connectRepository(v['repo']!, v['pass']!, v['repeat']!);
      panel.close();
      if (context.mounted) await managePanel(context, c, name);
    },
  );
}

Future<void> managePanel(BuildContext context, WorkspaceController c, String name) {
  return showPanel(
    context,
    c,
    title: name,
    body: (ctx, panel, rebuild) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      ActionRow('Choose Story', desc: 'Join an existing story or publish the current one', onTap: () {
        panel.close();
        chooseStoryPanel(context, c, name);
      }),
      ActionRow('Collaborators and My Signature', onTap: () {
        panel.close();
        teamPanel(context, c, name);
      }),
      const SizedBox(height: 4),
      Soft('Disconnect', () {
        panel.close();
        confirmPanel(
          context,
          c,
          title: 'Disconnect',
          message:
              'Stories from $name will be kept as local copies. Later changes will no longer sync, and nothing is deleted from the remote.',
          action: 'Disconnect',
          onConfirm: () => c.disconnectRepository(name),
        );
      }, danger: true),
    ]),
  );
}

Future<void> chooseStoryPanel(BuildContext context, WorkspaceController c, String repo) async {
  final StoryCatalog catalog;
  try {
    catalog = await c.loadCatalog(repo);
  } on AppError catch (e) {
    c.toast(e.message);
    return;
  }
  if (!context.mounted) return;
  final connection = c.repo(repo)!;
  final available = catalog.stories.where((i) => c.state.link(i.id) == null).toList();
  final current = c.current;
  final share = c.link == null && connection.write && !catalog.isLegacy && !catalog.contains(current.storyId);
  final visibility = connection.isPrivate ? 'private repository' : 'public repository';
  return showPanel(
    context,
    c,
    title: 'Choose Story',
    body: (ctx, panel, rebuild) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(padding: const EdgeInsets.only(bottom: 8), child: Text('$repo · $visibility', style: TextStyle(color: ctx.pal.sub))),
      if (available.isEmpty) const Text('No stories available to join'),
      for (final i in available)
        ActionRow(i.name, desc: 'Join story · ${i.id.substring(0, 8)}', onTap: () {
          panel.close();
          confirmPanel(
            context,
            c,
            title: 'Join Story',
            message: 'Join “${i.name}” from $repo? No other stories will be uploaded.',
            action: 'Join',
            onConfirm: () async {
              await c.joinStory(repo, i.id, catalog.head);
              c.toast('Story joined');
            },
          );
        }),
      if (share)
        ActionRow('Publish “${current.name}”',
            desc: 'Share all main lines, branches, tasks and history of this story, encrypted', icon: Icons.link, onTap: () {
          panel.close();
          confirmPanel(
            context,
            c,
            title: 'Confirm Sharing',
            message:
                'Publish all main lines, branches, tasks and history of “${current.name}”, encrypted, to the $visibility $repo. Members with the passphrase and repository access can read it.',
            action: 'Publish',
            onConfirm: () async {
              await c.publishCurrentStory(repo, catalog.head);
              c.toast('Current story published');
            },
          );
        }),
      if (catalog.isLegacy) const Text('The legacy format is read-only. Upgrade the snapshot on your Mac first.'),
    ]),
  );
}

Future<void> teamPanel(BuildContext context, WorkspaceController c, String repo) async {
  final List<Collaborator> people;
  try {
    people = await c.collaborators(repo);
  } on AppError catch (e) {
    c.toast(e.message);
    return;
  }
  if (!context.mounted) return;
  final cn = c.repo(repo)!;
  final canWrite = cn.write;
  final signature = TextEditingController(text: '${cn.signatures['${c.user!.id}'] ?? ''}');
  return showPanel(
    context,
    c,
    title: 'Collaborators',
    submit: canWrite ? 'Save signature' : null,
    onSubmit: canWrite
        ? (panel) async {
            if (signature.text.trim().isEmpty) throw AppError('Enter a signature.');
            await c.saveSignature(repo, signature.text);
            panel.close();
            c.toast('Signature saved');
          }
        : null,
    body: (ctx, panel, rebuild) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(repo, style: TextStyle(color: ctx.pal.sub))),
      if (canWrite)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: TextField(
            controller: signature,
            maxLength: 40,
            decoration: fieldDecoration(labelText: 'My signature · shared in the repository once saved', counterText: ''),
          ),
        ),
      Text('Members · ${people.length}', style: const TextStyle(fontWeight: FontWeight.w700)),
      const SizedBox(height: 6),
      for (final u in people)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(children: [
            Expanded(child: Text(c.who(u, cn))),
            Text(u.role ?? '', style: TextStyle(color: ctx.pal.sub, fontSize: 12)),
          ]),
        ),
      if (canWrite && cn.admin) ...[
        const SizedBox(height: 10),
        Align(
          alignment: Alignment.centerLeft,
          child: Soft('Invite collaborator', () {
            panel.close();
            _invitePanel(context, c, repo);
          }, icon: Icons.add),
        ),
      ],
    ]),
  );
}

Future<void> _invitePanel(BuildContext context, WorkspaceController c, String repo) {
  return formPanel(
    context,
    c,
    title: 'Invite collaborator',
    fields: const [FieldSpec('login', 'GitHub username')],
    note: 'Invite a collaborator with write access to $repo.',
    submit: 'Review invitation',
    onSubmit: (v, panel) async {
      final login = v['login']!.trim();
      panel.close();
      await confirmPanel(
        context,
        c,
        title: 'Send Invitation',
        message: 'Grant @$login write access to $repo?',
        action: 'Send',
        onConfirm: () async {
          await c.invite(repo, login);
          c.toast('Invitation sent');
        },
      );
    },
  );
}
