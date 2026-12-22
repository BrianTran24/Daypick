// GitHub sign-in, account and invitations.
import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/errors.dart';
import '../../domain/entities/github.dart';
import '../controllers/workspace_controller.dart';
import '../theme/palette.dart';
import '../widgets/common.dart';
import 'panel.dart';
import 'repository_dialogs.dart';

Future<void> loginPanel(BuildContext context, WorkspaceController c) {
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
      final code = await c.startSignIn();
      panel.close();
      if (!context.mounted) return;
      unawaited(_deviceCodePanel(context, c, code));
    },
  );
}

Future<void> _deviceCodePanel(BuildContext context, WorkspaceController c, DeviceCode code) async {
  var open = true;
  Timer? timer;
  Future<void> poll() async {
    if (!open) return;
    try {
      final wait = await c.pollSignIn();
      if (!open) return;
      if (wait != null) {
        timer = Timer(wait, poll);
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

  timer = Timer(code.wait, poll);
  unawaited(c.openDevicePage());
  await showPanel(
    context,
    c,
    title: 'Confirm sign-in on GitHub',
    body: (ctx, panel, rebuild) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('Enter the code below in your browser. Don’t share it with anyone.', style: TextStyle(color: ctx.pal.sub)),
      const SizedBox(height: 12),
      Center(
        child: SelectableText(code.code,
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
      await c.cancelSignIn();
    } catch (_) {}
  }
}

Future<void> accountPanel(BuildContext context, WorkspaceController c) {
  final user = c.user;
  if (user == null) return loginPanel(context, c);
  return showPanel(
    context,
    c,
    title: '@${user.login}',
    body: (ctx, panel, rebuild) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      ActionRow('Received Invitations', onTap: () {
        panel.close();
        invitationsPanel(context, c);
      }),
      ActionRow('All repositories', desc: '${c.repos.length} connected', onTap: () {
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
          onConfirm: c.signOut,
        );
      }, danger: true),
    ]),
  );
}

Future<void> invitationsPanel(BuildContext context, WorkspaceController c) async {
  final List<Invitation> items;
  try {
    items = await c.invitations();
  } on AppError catch (e) {
    c.toast(e.message);
    return;
  }
  if (!context.mounted) return;
  return showPanel(
    context,
    c,
    title: 'Received Invitations',
    body: (ctx, panel, rebuild) => items.isEmpty
        ? const Text('No repository invitations')
        : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (final offer in items)
              ActionRow(offer.repo, desc: 'From @${offer.from}', onTap: () {
                panel.close();
                _offerPanel(context, c, offer);
              }),
          ]),
  );
}

Future<void> _offerPanel(BuildContext context, WorkspaceController c, Invitation offer) {
  return showPanel(
    context,
    c,
    title: offer.repo,
    submit: 'Accept invitation',
    body: (ctx, panel, rebuild) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(
        'Invitation from @${offer.from}. After accepting, you still need to enter the repository passphrase and choose a story to join.',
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
            message: offer.repo,
            action: 'Decline',
            onConfirm: () => c.answerInvitation(offer, accept: false),
          );
        }, danger: true),
      ),
    ]),
    onSubmit: (panel) async {
      await c.answerInvitation(offer, accept: true);
      panel.close();
      if (!context.mounted) return;
      if (c.repo(offer.repo) != null) {
        await chooseStoryPanel(context, c, offer.repo);
      } else {
        await connectPanel(context, c, offer.repo);
      }
    },
  );
}
