// GitHub, repository, story and backup dialogs. Port of the popup flows in client.js.
import 'dart:async';
import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';

import '../app_controller.dart';
import '../model.dart';
import 'panel.dart';
import 'theme.dart';
import 'widgets.dart';

Future<void> namesForm(BuildContext context, AppController c,
    {required String type, required String title, String? parent}) {
  return formPanel(
    context,
    c,
    title: title,
    fields: const [FieldSpec('name', 'Name', maxLength: 100)],
    submit: 'Create',
    onSubmit: (v, panel) async {
      final r = await c.run(type, {'name': v['name'], 'parent': parent});
      panel.close();
      c.showBranch((r['branch'] as String?) ?? 'main');
    },
  );
}

Future<void> storiesPanel(BuildContext context, AppController c) {
  final all = <dynamic, Json>{for (final l in c.allLines) storyID(l): l}.values.toList();
  return showPanel(
    context,
    c,
    title: 'Switch Story',
    body: (ctx, panel, rebuild) {
      final links = (c.state['links'] as List).cast<Json>();
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final l in all)
          ActionRow(
            '${l['name']}',
            desc: links.any((k) => k['id'] == storyID(l))
                ? 'Shared · ${links.firstWhere((k) => k['id'] == storyID(l))['repo']}'
                : 'Local story',
            onTap: () async {
              panel.close();
              await c.changeLine(l['id'] as String);
            },
          ),
        ActionRow('New local story', icon: Icons.add, onTap: () {
          panel.close();
          namesForm(context, c, type: 'newStory', title: 'New Story');
        }),
        ActionRow('Link Repository', icon: Icons.link, onTap: () {
          panel.close();
          reposPanel(context, c);
        }),
      ]);
    },
  );
}

// ---- GitHub account ---------------------------------------------------------------------------

Future<void> loginPanel(BuildContext context, AppController c) {
  return showPanel(
    context,
    c,
    title: 'Sign in to GitHub',
    submit: 'Continue',
    body: (ctx, panel, rebuild) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(
        'Sign in through your system browser. Daypick will request permission to read and write repositories and to read organization information, for encrypted sync, invitations and task assignment.',
        style: TextStyle(color: ctx.pal.sub),
      ),
      const SizedBox(height: 8),
      Text('Signing in does not upload your local stories.', style: TextStyle(color: ctx.pal.sub)),
    ]),
    onSubmit: (panel) async {
      final result = await c.run('login', {}, 'Getting a sign-in code…');
      panel.close();
      unawaited(_deviceCodePanel(context, c, result));
    },
  );
}

Future<void> _deviceCodePanel(BuildContext context, AppController c, Json result) async {
  var open = true;
  Timer? timer;
  Future<void> poll() async {
    if (!open) return;
    try {
      final r = await c.run('poll');
      if (!open) return;
      if (r['wait'] != null) {
        timer = Timer(Duration(milliseconds: r['wait'] as int), poll);
      } else {
        open = false;
        if (context.mounted && Navigator.of(context).canPop()) Navigator.of(context).pop();
        c.toast('Signed in to GitHub');
      }
    } on AppError catch (e) {
      open = false;
      if (context.mounted && Navigator.of(context).canPop()) Navigator.of(context).pop();
      c.toast(e.message);
    }
  }

  timer = Timer(Duration(milliseconds: result['wait'] as int), poll);
  unawaited(c.openDevicePage());
  await showPanel(
    context,
    c,
    title: 'Confirm sign-in on GitHub',
    body: (ctx, panel, rebuild) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('Enter the code below in your browser. Don’t share it with anyone.', style: TextStyle(color: ctx.pal.sub)),
      const SizedBox(height: 12),
      Center(
        child: SelectableText('${result['code']}',
            style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w800, letterSpacing: 4, fontFeatures: [FontFeature.tabularFigures()])),
      ),
      const SizedBox(height: 12),
      ActionRow('Open the GitHub authorization page', desc: 'github.com/login/device', onTap: c.openDevicePage),
      const Text('Waiting for authorization…'),
    ]),
  );
  // The panel was closed (by the user or after sign-in): stop polling and drop the pending flow.
  final wasOpen = open;
  open = false;
  timer?.cancel();
  if (wasOpen) {
    try {
      await c.run('cancelLogin');
    } catch (_) {}
  }
}

Future<void> accountPanel(BuildContext context, AppController c) {
  if (c.user == null) return loginPanel(context, c);
  return showPanel(
    context,
    c,
    title: '@${c.user!['login']}',
    body: (ctx, panel, rebuild) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      ActionRow('Received Invitations', onTap: () {
        panel.close();
        invitationsPanel(context, c);
      }),
      ActionRow('All repositories', desc: '${(c.state['repos'] as List).length} connected', onTap: () {
        panel.close();
        reposPanel(context, c);
      }),
      ActionRow('Re-verify GitHub', onTap: () {
        panel.close();
        loginPanel(context, c);
      }),
      const SizedBox(height: 4),
      Soft('Sign out', () {
        panel.close();
        confirmPanel(
          context,
          c,
          title: 'Sign out of GitHub',
          message:
              'Remove the current sign-in, repository passphrases and shared stories on this computer? Your private local stories and GitHub repositories will be kept.',
          action: 'Sign out',
          onConfirm: () => c.run('logout', {'confirm': true}),
        );
      }, danger: true),
    ]),
  );
}

Future<void> invitationsPanel(BuildContext context, AppController c) async {
  final Json r;
  try {
    r = await c.run('invitations', {}, 'Loading invitations…');
  } on AppError catch (e) {
    c.toast(e.message);
    return;
  }
  final items = (r['items'] as List).cast<Json>();
  if (!context.mounted) return;
  return showPanel(
    context,
    c,
    title: 'Received Invitations',
    body: (ctx, panel, rebuild) => items.isEmpty
        ? const Text('No repository invitations')
        : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (final offer in items)
              ActionRow('${offer['repo']}', desc: 'From @${offer['from']}', onTap: () {
                panel.close();
                _offerPanel(context, c, offer);
              }),
          ]),
  );
}

Future<void> _offerPanel(BuildContext context, AppController c, Json offer) {
  return showPanel(
    context,
    c,
    title: '${offer['repo']}',
    submit: 'Accept invitation',
    body: (ctx, panel, rebuild) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(
        'Invitation from @${offer['from']}. After accepting, you still need to enter the repository passphrase and choose a story to join.',
        style: TextStyle(color: ctx.pal.sub),
      ),
      const SizedBox(height: 10),
      Align(
        alignment: Alignment.centerLeft,
        child: Soft('Decline invitation', () {
          panel.close();
          confirmPanel(
            context,
            c,
            title: 'Decline invitation',
            message: '${offer['repo']}',
            action: 'Decline',
            onConfirm: () => c.run('answer', {...offer, 'accept': false, 'confirm': true}, 'Working…'),
          );
        }, danger: true),
      ),
    ]),
    onSubmit: (panel) async {
      await c.run('answer', {...offer, 'accept': true, 'confirm': true}, 'Accepting invitation…');
      panel.close();
      final repo = '${offer['repo']}';
      if (!context.mounted) return;
      if ((c.state['repos'] as List).any((r) => r['name'] == repo)) {
        await chooseStoryPanel(context, c, repo);
      } else {
        await connectPanel(context, c, repo);
      }
    },
  );
}

// ---- repositories -----------------------------------------------------------------------------

Future<void> reposPanel(BuildContext context, AppController c) {
  if (c.user == null) return loginPanel(context, c);
  return showPanel(
    context,
    c,
    title: 'Link Repository',
    body: (ctx, panel, rebuild) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final r in (c.state['repos'] as List).cast<Json>())
        ActionRow('${r['name']}', desc: r['write'] == true ? 'Connected' : 'Connected · Read-only', onTap: () {
          panel.close();
          managePanel(context, c, '${r['name']}');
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

Future<void> _createPanel(BuildContext context, AppController c) {
  return formPanel(
    context,
    c,
    title: 'Create private repository',
    fields: const [FieldSpec('name', 'Repository name', initial: 'daypick-data')],
    note: 'This creates a private repository with a README. No stories will be uploaded.',
    submit: 'Create',
    onSubmit: (v, panel) async {
      final r = await c.run('create', {'name': v['name'], 'confirm': true}, 'Creating repository…');
      panel.close();
      if (context.mounted) await connectPanel(context, c, '${r['name']}');
    },
  );
}

Future<void> connectPanel(BuildContext context, AppController c, [String repo = '']) {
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
      final r = await c.run('connect', {'repo': v['repo'], 'pass': v['pass'], 'repeat': v['repeat']}, 'Verifying repository and passphrase…');
      panel.close();
      if (context.mounted) await managePanel(context, c, '${r['repo']}');
    },
  );
}

Future<void> managePanel(BuildContext context, AppController c, String name) {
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
          onConfirm: () => c.run('disconnect', {'repo': name, 'confirm': true}),
        );
      }, danger: true),
    ]),
  );
}

Future<void> chooseStoryPanel(BuildContext context, AppController c, String repo) async {
  final Json r;
  try {
    r = await c.run('catalog', {'repo': repo}, 'Reading the encrypted story catalog…');
  } on AppError catch (e) {
    c.toast(e.message);
    return;
  }
  if (!context.mounted) return;
  final connection = (c.state['repos'] as List).cast<Json>().firstWhere((x) => x['name'] == repo);
  final links = (c.state['links'] as List).cast<Json>();
  final catalogItems = (r['items'] as List).cast<Json>();
  final available = catalogItems.where((i) => !links.any((k) => k['id'] == i['id'])).toList();
  final current = c.current;
  final share = c.link == null &&
      connection['write'] == true &&
      r['legacy'] != true &&
      !catalogItems.any((i) => i['id'] == storyID(current));
  final visibility = connection['private'] == true ? 'private repository' : 'public repository';
  return showPanel(
    context,
    c,
    title: 'Choose Story',
    body: (ctx, panel, rebuild) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(padding: const EdgeInsets.only(bottom: 8), child: Text('$repo · $visibility', style: TextStyle(color: ctx.pal.sub))),
      if (available.isEmpty) const Text('No stories available to join'),
      for (final i in available)
        ActionRow('${i['name']}', desc: 'Join story · ${'${i['id']}'.substring(0, 8)}', onTap: () {
          panel.close();
          confirmPanel(
            context,
            c,
            title: 'Join Story',
            message: 'Join “${i['name']}” from $repo? No other stories will be uploaded.',
            action: 'Join',
            onConfirm: () async {
              c.showBranch('main');
              await c.run('join', {'repo': repo, 'id': i['id'], 'head': r['head'], 'confirm': true}, 'Decrypting and joining…');
              c.toast('Story joined');
            },
          );
        }),
      if (share)
        ActionRow('Publish “${current['name']}”',
            desc: 'Share all main lines, branches, tasks and history of this story, encrypted', icon: Icons.link, onTap: () {
          panel.close();
          confirmPanel(
            context,
            c,
            title: 'Confirm Sharing',
            message:
                'Publish all main lines, branches, tasks and history of “${current['name']}”, encrypted, to the $visibility $repo. Members with the passphrase and repository access can read it.',
            action: 'Publish',
            onConfirm: () async {
              await c.run('publish', {'line': current['id'], 'repo': repo, 'head': r['head'], 'confirm': true}, 'Publishing…');
              c.toast('Current story published');
            },
          );
        }),
      if (r['legacy'] == true) const Text('The legacy format is read-only. Upgrade the snapshot on your Mac first.'),
    ]),
  );
}

Future<void> teamPanel(BuildContext context, AppController c, String repo) async {
  final Json r;
  try {
    r = await c.run('people', {'repo': repo}, 'Loading collaborators…');
  } on AppError catch (e) {
    c.toast(e.message);
    return;
  }
  if (!context.mounted) return;
  final cn = (c.state['repos'] as List).cast<Json>().firstWhere((x) => x['name'] == repo);
  final people = (r['people'] as List).cast<Json>();
  final canWrite = cn['write'] == true;
  final signature = TextEditingController(text: '${(cn['signatures'] as Map?)?['${c.user!['id']}'] ?? ''}');
  return showPanel(
    context,
    c,
    title: 'Collaborators',
    submit: canWrite ? 'Save signature' : null,
    onSubmit: canWrite
        ? (panel) async {
            if (signature.text.trim().isEmpty) throw AppError('Enter a signature.');
            await c.run('signature', {'repo': repo, 'name': signature.text, 'confirm': true}, 'Saving signature, encrypted…');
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
            Text('${u['role'] ?? ''}', style: TextStyle(color: ctx.pal.sub, fontSize: 12)),
          ]),
        ),
      if (canWrite && cn['admin'] == true) ...[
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

Future<void> _invitePanel(BuildContext context, AppController c, String repo) {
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
          await c.run('invite', {'repo': repo, 'login': login, 'confirm': true}, 'Sending invitation…');
          c.toast('Invitation sent');
        },
      );
    },
  );
}

// ---- backups ----------------------------------------------------------------------------------

Future<void> backupMenuPanel(BuildContext context, AppController c) {
  return showPanel(
    context,
    c,
    title: 'Encrypted Backup',
    body: (ctx, panel, rebuild) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      ActionRow('Export all stories', desc: 'Save as a Daypick .enc file', onTap: () {
        panel.close();
        _backupPanel(context, c, export: true);
      }),
      ActionRow('Import encrypted backup', desc: 'Compatible with local encrypted backups from the Mac app', onTap: () {
        panel.close();
        _backupPanel(context, c, export: false);
      }),
    ]),
  );
}

Future<void> _backupPanel(BuildContext context, AppController c, {required bool export}) {
  return formPanel(
    context,
    c,
    title: export ? 'Export Encrypted Backup' : 'Import from Backup',
    fields: [
      const FieldSpec('pass', 'Passphrase', password: true, minLength: 12),
      if (export) const FieldSpec('repeat', 'Confirm passphrase', password: true),
    ],
    note: export
        ? 'All stories will be exported, without account credentials.'
        : 'Only stories that don’t exist on this computer will be added. If any ID is duplicated, the whole import is canceled.',
    submit: 'Choose File',
    onSubmit: (v, panel) async {
      if (export && v['pass'] != v['repeat']) throw AppError('The passphrases don’t match');
      final done = export ? await c.exportBackup(v['pass']!) : await c.importBackup(v['pass']!);
      if (done) {
        panel.close();
        c.toast('Done');
      }
    },
  );
}
