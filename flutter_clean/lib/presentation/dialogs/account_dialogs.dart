// GitHub sign-in, account and invitations.
import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/errors.dart';
import '../../domain/entities/github.dart';
import '../controllers/workspace_controller.dart';
import '../theme/palette.dart';
import '../widgets/common.dart';
import 'language_dialog.dart';
import 'panel.dart';
import 'repository_dialogs.dart';

Future<void> loginPanel(BuildContext context, WorkspaceController c) {
  return showPanel(
    context,
    c,
    title: c.t.signInToGithub,
    submit: c.t.continueLabel,
    body: (ctx, panel, rebuild) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(
        c.t.signInThroughYourSystemBrowser,
        style: TextStyle(color: ctx.pal.sub),
      ),
      const SizedBox(height: 8),
      Text(c.t.signingInDoesNotUploadYour, style: TextStyle(color: ctx.pal.sub)),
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
        c.toast(c.t.signedInToGithub);
      }
    } on AppError catch (e) {
      open = false;
      if (context.mounted && Navigator.of(context).canPop()) Navigator.of(context).pop();
      c.toastError(e);
    }
  }

  timer = Timer(code.wait, poll);
  unawaited(c.openDevicePage());
  await showPanel(
    context,
    c,
    title: c.t.confirmSignInOnGithub,
    body: (ctx, panel, rebuild) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(c.t.enterTheCodeBelowInYour, style: TextStyle(color: ctx.pal.sub)),
      const SizedBox(height: 12),
      Center(
        child: SelectableText(code.code,
            style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w800, letterSpacing: 4, fontFeatures: [FontFeature.tabularFigures()])),
      ),
      const SizedBox(height: 12),
      ActionRow(c.t.openTheGithubAuthorizationPage, desc: 'github.com/login/device', onTap: c.openDevicePage),
      Text(c.t.waitingForAuthorization),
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
      ActionRow(c.t.receivedInvitations, onTap: () {
        panel.close();
        invitationsPanel(context, c);
      }),
      ActionRow(c.t.allRepositories, desc: c.t.connected('${c.repos.length}'), onTap: () {
        panel.close();
        reposPanel(context, c);
      }),
      ActionRow(c.t.reVerifyGithub, onTap: () {
        panel.close();
        loginPanel(context, c);
      }),
      ActionRow(c.t.language, desc: c.lang.name, onTap: () {
        panel.close();
        languagePanel(context, c);
      }),
      const SizedBox(height: 4),
      Soft(c.t.signOut, () {
        panel.close();
        confirmPanel(
          context,
          c,
          title: c.t.signOutOfGithub,
          message:
              c.t.removeTheCurrentSignInRepository,
          action: c.t.signOut,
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
    c.toastError(e);
    return;
  }
  if (!context.mounted) return;
  return showPanel(
    context,
    c,
    title: c.t.receivedInvitations,
    body: (ctx, panel, rebuild) => items.isEmpty
        ? Text(c.t.noRepositoryInvitations)
        : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (final offer in items)
              ActionRow(offer.repo, desc: c.t.from('${offer.from}'), onTap: () {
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
    submit: c.t.acceptInvitation,
    body: (ctx, panel, rebuild) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(
        c.t.invitationFromAfterAcceptingYouStill('${offer.from}'),
        style: TextStyle(color: ctx.pal.sub),
      ),
      const SizedBox(height: 10),
      Align(
        alignment: Alignment.centerLeft,
        child: Soft(c.t.declineInvitation, () {
          panel.close();
          confirmPanel(
            context,
            c,
            title: c.t.declineInvitation,
            message: offer.repo,
            action: c.t.decline,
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
