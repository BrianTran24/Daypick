// The task editor: create a task, or view and change one.
import 'package:flutter/material.dart';

import '../../core/dates.dart';
import '../../core/errors.dart';
import '../../domain/entities/github.dart';
import '../../domain/entities/task.dart';
import '../../domain/usecases/tasks/task_use_cases.dart';
import '../controllers/workspace_controller.dart';
import '../theme/palette.dart';
import '../widgets/common.dart';
import 'panel.dart';
import 'story_dialogs.dart';

const _colorNames = {
  'red': 'Red',
  'orange': 'Orange',
  'yellow': 'Yellow',
  'green': 'Green',
  'teal': 'Teal',
  'blue': 'Blue',
  'purple': 'Purple',
  'pink': 'Pink',
};

/// Opens the editor for [item], or a new task when [item] is null.
Future<void> openEditor(BuildContext context, WorkspaceController c, {TaskItem? item, int status = 0, String? date}) {
  final t = item?.task;
  final b = item?.branch ?? c.currentBranch;
  final title = TextEditingController(text: t?.title ?? '');
  final notes = TextEditingController(text: t?.notes ?? '');
  final tagName = TextEditingController();
  var branchId = b.id;
  var statusId = t?.status ?? status;
  var priority = t?.priority ?? 1;
  var dayText = t?.day ?? date ?? day();
  var due = t?.due ?? 1439;
  var tagColor = 'blue';
  var tags = <Tag>[for (final x in t?.tags ?? const <Tag>[]) Tag(Map<String, dynamic>.from(x.json))];
  var assigned = <Member>[...?t?.assignees];
  var peopleList = <Collaborator>[];
  var assigneesChanged = false;
  final link = c.link;
  final presets = <String, Tag>{
    for (final l in c.storyLines)
      for (final br in l.branches)
        for (final task in br.ownTasks)
          for (final tg in task.tags) tg.name.toLowerCase(): Tag(Map<String, dynamic>.from(tg.json)),
  };

  void addTag() {
    final name = tagName.text.trim();
    if (name.isEmpty) return;
    tags = tags.where((x) => x.name.toLowerCase() != name.toLowerCase()).toList();
    tags.add(Tag.of(name, tagColor));
    tagName.clear();
  }

  return showPanel(
    context,
    c,
    title: t != null ? 'Task details' : 'New task',
    submit: t != null ? 'Save changes' : 'Create task',
    width: 560,
    onSubmit: (panel) async {
      addTag();
      await c.saveTask(
        branchId: branchId,
        taskId: t?.id,
        patch: TaskPatch(
          title: title.text.trim(),
          notes: notes.text,
          day: dayText,
          due: due,
          status: statusId,
          priority: priority,
          tags: tags,
          assignees: assigneesChanged ? assigned : null,
        ),
      );
      panel.close();
    },
    body: (ctx, panel, rebuild) {
      final p = ctx.pal;
      Future<void> pickDate() async {
        final parsed = DateTime.tryParse('${dayText.isEmpty ? day() : dayText}T00:00:00') ?? DateTime.now();
        final d = await showDatePicker(context: ctx, initialDate: parsed, firstDate: DateTime(2000), lastDate: DateTime(2100));
        if (d != null) {
          dayText = dateKey(d);
          rebuild();
        }
      }

      Future<void> pickTime() async {
        final r = await showTimePicker(context: ctx, initialTime: TimeOfDay(hour: due ~/ 60, minute: due % 60));
        if (r != null) {
          due = r.hour * 60 + r.minute;
          rebuild();
        }
      }

      final branchChoices = {
        for (final br in c.branches)
          if (t == null || br.id == b.id) br.id: br.isMain ? 'Main line' : br.name
      };
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        TextField(
          controller: title,
          autofocus: true,
          maxLength: 500,
          decoration: fieldDecoration(labelText: 'Task name', hintText: 'What needs to be done?', counterText: ''),
        ),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(
            child: Choice<String>(
              label: 'Branch',
              value: branchId,
              items: branchChoices,
              onChanged: (v) {
                branchId = v;
                rebuild();
              },
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Choice<int>(
              label: 'Status',
              value: statusId,
              items: {for (final col in c.columns) col.id: col.name},
              onChanged: (v) {
                statusId = v;
                rebuild();
              },
            ),
          ),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: Soft(dayText.isEmpty ? 'No deadline' : dayText, pickDate, icon: Icons.event)),
          const SizedBox(width: 10),
          Expanded(child: Soft(timeText(due), pickTime, icon: Icons.schedule)),
          const SizedBox(width: 10),
          Expanded(
            child: Choice<int>(
              label: 'Priority',
              value: priority,
              items: {for (final v in [2, 1, 0]) v: priorityNames[v]},
              onChanged: (v) {
                priority = v;
                rebuild();
              },
            ),
          ),
        ]),
        const SizedBox(height: 10),
        TextField(
          controller: notes,
          minLines: 3,
          maxLines: 6,
          decoration: fieldDecoration(labelText: 'Notes', hintText: 'Add more details'),
        ),
        const SizedBox(height: 12),
        Row(children: [
          const Expanded(child: Text('Assignees', style: TextStyle(fontWeight: FontWeight.w700))),
          Soft(link != null ? 'Choose collaborators' : 'Link Repository', () async {
            if (link == null) {
              c.toast('Save the task first, then link a repository from the lower left.');
              return;
            }
            try {
              peopleList = await c.collaborators(link.repo);
              rebuild();
            } on AppError catch (e) {
              c.toast(e.message);
            }
          }),
        ]),
        const SizedBox(height: 6),
        if (peopleList.isEmpty)
          Text(assigned.isEmpty ? 'No assignees' : assigned.map((u) => c.who(u)).join(', '), style: TextStyle(color: p.sub))
        else
          for (final u in peopleList)
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: assigned.any((m) => m.id == u.id),
              title: Text(c.who(u)),
              onChanged: (v) {
                assigneesChanged = true;
                assigned = assigned.where((m) => m.id != u.id).toList();
                if (v == true) assigned.add(u);
                rebuild();
              },
            ),
        const SizedBox(height: 12),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (var i = 0; i < tags.length; i++)
            TagChip(tags[i], onRemove: () {
              tags.removeAt(i);
              rebuild();
            }),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(
            flex: 3,
            child: TextField(
              controller: tagName,
              maxLength: 36,
              decoration: fieldDecoration(hintText: 'Tag name', counterText: ''),
              onSubmitted: (_) {
                addTag();
                rebuild();
              },
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 2,
            child: Choice<String>(
              label: 'Color',
              value: tagColor,
              items: _colorNames,
              onChanged: (v) {
                tagColor = v;
                rebuild();
              },
            ),
          ),
          IconBtn(Icons.add, 'Add tag', () {
            addTag();
            rebuild();
          }),
        ]),
        if (presets.isNotEmpty) ...[
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final preset in presets.values)
              InkWell(
                onTap: () {
                  tagName.text = preset.name;
                  tagColor = preset.color;
                  addTag();
                  rebuild();
                },
                child: TagChip(preset),
              ),
          ]),
        ],
        if (item != null) ...[
          const SizedBox(height: 14),
          Row(children: [
            if (b.isMain)
              Soft('New branch from task', () {
                panel.close();
                namesForm(context, c, kind: NameKind.branch, title: 'New branch from task', parentTaskId: item.task.id);
              }),
            const Spacer(),
            Soft('Delete task', () {
              panel.close();
              confirmPanel(
                context,
                c,
                title: 'Delete task',
                message: 'Delete “${item.task.title}”?${link != null ? ' Other collaborators will be affected after syncing.' : ''}',
                action: 'Delete',
                onConfirm: () => c.deleteTask(item),
              );
            }, danger: true),
          ]),
        ],
      ]);
    },
  );
}
