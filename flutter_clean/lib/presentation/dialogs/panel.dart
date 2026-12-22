// Modal panels. A panel shows a title, a body and optionally a submit button. The submit handler
// runs one action at a time; errors are shown inside the panel.
import 'package:flutter/material.dart';

import '../../core/errors.dart';
import '../controllers/workspace_controller.dart';
import '../l10n/problem_text.dart';
import '../theme/palette.dart';
import '../widgets/common.dart';

class PanelHandle {
  PanelHandle(this._context);
  final BuildContext _context;
  void close() {
    if (Navigator.of(_context).canPop()) Navigator.of(_context).pop();
  }
}

/// A mistake in a form, already in the app's language.
class InputError implements Exception {
  InputError(this.message);
  final String message;
}

typedef Submit = Future<void> Function(PanelHandle panel);

/// Shows a panel. [body] builds the content; call [rebuild] (the setState it receives) to refresh it.
Future<void> showPanel(
  BuildContext context,
  WorkspaceController c, {
  required String title,
  required Widget Function(BuildContext context, PanelHandle panel, void Function() rebuild) body,
  String? submit,
  Submit? onSubmit,
  double width = 460,
  VoidCallback? onClosed,
}) async {
  c.dialogOpen = true;
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => _Panel(c: c, title: title, body: body, submit: submit, onSubmit: onSubmit, width: width),
  );
  c.dialogOpen = false;
  onClosed?.call();
}

class _Panel extends StatefulWidget {
  const _Panel({
    required this.c,
    required this.title,
    required this.body,
    required this.submit,
    required this.onSubmit,
    required this.width,
  });
  final WorkspaceController c;
  final String title;
  final Widget Function(BuildContext, PanelHandle, void Function()) body;
  final String? submit;
  final Submit? onSubmit;
  final double width;

  @override
  State<_Panel> createState() => _PanelState();
}

class _PanelState extends State<_Panel> {
  bool working = false;
  String? error;

  Future<void> submit() async {
    if (working || widget.onSubmit == null) return;
    setState(() {
      working = true;
      error = null;
    });
    try {
      await widget.onSubmit!(PanelHandle(context));
    } on AppError catch (e) {
      if (mounted) setState(() => error = problemText(widget.c.t, e));
    } on InputError catch (e) {
      if (mounted) setState(() => error = e.message);
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final handle = PanelHandle(context);
    return Dialog(
      backgroundColor: p.side,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: widget.width, maxHeight: MediaQuery.of(context).size.height * 0.9),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 14, 10, 4),
            child: Row(children: [
              Expanded(child: Text(widget.title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
              IconBtn(Icons.close, widget.c.t.close, working ? null : handle.close),
            ]),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(22, 6, 22, 14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                widget.body(context, handle, () => setState(() {})),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(error!, style: TextStyle(color: p.red)),
                  ),
              ]),
            ),
          ),
          if (widget.submit != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 0, 22, 16),
              child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                Soft(widget.c.t.cancel, working ? null : handle.close),
                const SizedBox(width: 8),
                Soft(working ? widget.c.t.working : widget.submit!, working ? null : submit, primary: true),
              ]),
            ),
        ]),
      ),
    );
  }
}

/// Describes one text input of a [formPanel].
class FieldSpec {
  const FieldSpec(this.name, this.label, {this.initial = '', this.password = false, this.required = true, this.maxLength, this.hint, this.minLength});
  final String name, label, initial;
  final bool password, required;
  final int? maxLength, minLength;
  final String? hint;
}

typedef FormSubmit = Future<void> Function(Map<String, String> values, PanelHandle panel);

/// A panel made of text fields, an optional note and a submit button.
Future<void> formPanel(
  BuildContext context,
  WorkspaceController c, {
  required String title,
  required List<FieldSpec> fields,
  required String submit,
  required FormSubmit onSubmit,
  String? note,
  Widget? extra,
}) {
  final ctrls = {for (final f in fields) f.name: TextEditingController(text: f.initial)};
  return showPanel(
    context,
    c,
    title: title,
    submit: submit,
    onSubmit: (panel) async {
      final values = {for (final e in ctrls.entries) e.key: e.value.text};
      for (final f in fields) {
        final v = values[f.name]!;
        if (f.required && v.trim().isEmpty) throw InputError(c.t.required(f.label));
        if (f.minLength != null && f.required && v.trim().length < f.minLength!) {
          throw InputError(c.t.atLeastCharacters(f.label, '${f.minLength}'));
        }
      }
      await onSubmit(values, panel);
    },
    body: (ctx, panel, rebuild) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (var i = 0; i < fields.length; i++)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: TextField(
            controller: ctrls[fields[i].name],
            obscureText: fields[i].password,
            autofocus: i == 0,
            maxLength: fields[i].maxLength,
            decoration: fieldDecoration(labelText: fields[i].label, hintText: fields[i].hint, counterText: ''),
          ),
        ),
      if (note != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(note, style: TextStyle(color: ctx.pal.sub, fontSize: 13))),
      if (extra != null) extra,
    ]),
  );
}

/// A yes/no confirmation. [action] runs when the user confirms; the panel closes afterwards.
Future<void> confirmPanel(
  BuildContext context,
  WorkspaceController c, {
  required String title,
  required String message,
  required String action,
  required Future<void> Function() onConfirm,
}) {
  return showPanel(
    context,
    c,
    title: title,
    submit: action,
    onSubmit: (panel) async {
      await onConfirm();
      panel.close();
    },
    body: (ctx, panel, rebuild) => Text(message, style: TextStyle(color: ctx.pal.sub)),
  );
}
