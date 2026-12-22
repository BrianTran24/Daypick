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
    title: c.t.linkRepository,
    body: (ctx, panel, rebuild) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final r in c.repos)
        ActionRow(r.name, desc: r.write ? c.t.connected2 : c.t.connectedReadOnly, onTap: () {
          panel.close();
          managePanel(context, c, r.name);
        }),
      ActionRow(c.t.connectAnotherRepository,
          desc: c.t.enterTheRepositoryAddressAndWorkspace, icon: Icons.link, onTap: () {
        panel.close();
        connectPanel(context, c);
      }),
      ActionRow(c.t.createPrivateRepository, desc: c.t.createdUnderYourGithubAccount, icon: Icons.add, onTap: () {
        panel.close();
        _createPanel(context, c);
      }),
      ActionRow(c.t.receivedInvitations, onTap: () {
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
    title: c.t.createPrivateRepository,
    fields: [FieldSpec('name', c.t.repositoryName, initial: 'daypick-data')],
    note: c.t.thisCreatesAPrivateRepositoryWith,
    submit: c.t.create,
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
    title: c.t.connectGithubRepository,
    fields: [
      FieldSpec('repo', c.t.ownerRepository, initial: repo, hint: 'owner/repository'),
      FieldSpec('pass', c.t.workspacePassphraseLabel, password: true, minLength: 12),
      FieldSpec('repeat', c.t.enterAgainWhenSettingUpFor, password: true, required: false),
    ],
    note:
        c.t.forARepositoryThatIsAlready,
    submit: c.t.connect,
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
      ActionRow(c.t.chooseStory, desc: c.t.joinAnExistingStoryOrPublish, onTap: () {
        panel.close();
        chooseStoryPanel(context, c, name);
      }),
      ActionRow(c.t.collaboratorsAndMySignature, onTap: () {
        panel.close();
        teamPanel(context, c, name);
      }),
      const SizedBox(height: 4),
      Soft(c.t.disconnect, () {
        panel.close();
        confirmPanel(
          context,
          c,
          title: c.t.disconnect,
          message:
              c.t.storiesFromWillBeKeptAs(name),
          action: c.t.disconnect,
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
    c.toastError(e);
    return;
  }
  if (!context.mounted) return;
  final connection = c.repo(repo)!;
  final available = catalog.stories.where((i) => c.state.link(i.id) == null).toList();
  final current = c.current;
  final share = c.link == null && connection.write && !catalog.isLegacy && !catalog.contains(current.storyId);
  final visibility = connection.isPrivate ? c.t.privateRepository : c.t.publicRepository;
  return showPanel(
    context,
    c,
    title: c.t.chooseStory,
    body: (ctx, panel, rebuild) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(padding: const EdgeInsets.only(bottom: 8), child: Text('$repo · $visibility', style: TextStyle(color: ctx.pal.sub))),
      if (available.isEmpty) Text(c.t.noStoriesAvailableToJoin),
      for (final i in available)
        ActionRow(i.name, desc: c.t.joinStory(i.id.substring(0, 8)), onTap: () {
          panel.close();
          confirmPanel(
            context,
            c,
            title: c.t.joinStory2,
            message: c.t.joinFromNoOtherStoriesWill(i.name, repo),
            action: c.t.join,
            onConfirm: () async {
              await c.joinStory(repo, i.id, catalog.head);
              c.toast(c.t.storyJoined);
            },
          );
        }),
      if (share)
        ActionRow(c.t.publish(current.name),
            desc: c.t.shareAllMainLinesBranchesTasks, icon: Icons.link, onTap: () {
          panel.close();
          confirmPanel(
            context,
            c,
            title: c.t.confirmSharing,
            message:
                c.t.publishAllMainLinesBranchesTasks(current.name, visibility, repo),
            action: c.t.publish2,
            onConfirm: () async {
              await c.publishCurrentStory(repo, catalog.head);
              c.toast(c.t.currentStoryPublished);
            },
          );
        }),
      if (catalog.isLegacy) Text(c.t.theLegacyFormatIsReadOnly),
    ]),
  );
}

Future<void> teamPanel(BuildContext context, WorkspaceController c, String repo) async {
  final List<Collaborator> people;
  try {
    people = await c.collaborators(repo);
  } on AppError catch (e) {
    c.toastError(e);
    return;
  }
  if (!context.mounted) return;
  final cn = c.repo(repo)!;
  final canWrite = cn.write;
  final signature = TextEditingController(text: '${cn.signatures['${c.user!.id}'] ?? ''}');
  return showPanel(
    context,
    c,
    title: c.t.collaborators,
    submit: canWrite ? c.t.saveSignature : null,
    onSubmit: canWrite
        ? (panel) async {
            if (signature.text.trim().isEmpty) throw InputError(c.t.enterASignature);
            await c.saveSignature(repo, signature.text);
            panel.close();
            c.toast(c.t.signatureSaved);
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
            decoration: fieldDecoration(labelText: c.t.mySignatureSharedInTheRepository, counterText: ''),
          ),
        ),
      Text(c.t.members('${people.length}'), style: const TextStyle(fontWeight: FontWeight.w700)),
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
          child: Soft(c.t.inviteCollaborator, () {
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
    title: c.t.inviteCollaborator,
    fields: [FieldSpec('login', c.t.githubUsername)],
    note: c.t.inviteACollaboratorWithWriteAccess(repo),
    submit: c.t.reviewInvitation,
    onSubmit: (v, panel) async {
      final login = v['login']!.trim();
      panel.close();
      await confirmPanel(
        context,
        c,
        title: c.t.sendInvitation,
        message: c.t.grantWriteAccessTo(login, repo),
        action: c.t.send,
        onConfirm: () async {
          await c.invite(repo, login);
          c.toast(c.t.invitationSent);
        },
      );
    },
  );
}
