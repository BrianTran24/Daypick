import 'package:daypick/core/dates.dart';
import 'package:daypick/core/errors.dart';
import 'package:daypick/core/json.dart';
import 'package:daypick/domain/entities/story_line.dart';
import 'package:daypick/domain/entities/task.dart';
import 'package:daypick/domain/entities/workspace.dart';
import 'package:daypick/domain/rules/github_names.dart';
import 'package:daypick/domain/rules/merge.dart';
import 'package:daypick/domain/rules/seed.dart';
import 'package:daypick/domain/rules/story_rules.dart';
import 'package:daypick/domain/rules/validation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the starting workspace is valid and has five tasks', () {
    final w = Workspace(seedWorkspace());
    validate(w.json['lines']);
    final total = w.lines.first.branches.fold<int>(0, (n, b) => n + b.tasks.length);
    expect(total, 5);
  });

  test('a task needs a title and a deadline', () {
    final l = newLine('Story');
    expect(() => editTask(l, l.main, null, {'title': ' ', 'day': day()}, null), throwsA(isA<AppError>()));
    expect(() => editTask(l, l.main, null, {'title': 'x'}, null), throwsA(isA<AppError>()));
  });

  test('editing records the stored activity kind and returns the same task when nothing changed', () {
    final l = newLine('Story');
    final t = editTask(l, l.main, null, {'title': 'A', 'day': '2026-05-01'}, null);
    expect(l.events.last['kind'], '新增');
    final moved = editTask(l, l.main, t, {'status': 2}, Member({'id': 1, 'login': 'alex'}));
    expect(l.events.last['kind'], '移至已完成');
    expect(l.events.last['author'], {
      'github': {'id': 1, 'login': 'alex'}
    });
    expect(identical(editTask(l, l.main, moved, {'status': 2}, null).json, moved.json), isTrue);
    validate([l.json]);
  });

  test('unknown fields written by other apps are kept on edit', () {
    final l = newLine('Story');
    final t = editTask(l, l.main, null, {'title': 'A', 'day': '2026-05-01'}, null);
    t.json['macOnly'] = {'x': 1};
    final edited = editTask(l, l.main, t, {'title': 'B'}, null);
    expect(edited.json['macOnly'], {'x': 1});
  });

  test('a branch from a task records its parent and gets a color slot', () {
    final l = newLine('Story');
    final t = editTask(l, l.main, null, {'title': 'A', 'day': '2026-05-01'}, null);
    final b = fork(l, 'Side', null, t.id);
    expect(b.parentTaskId, t.id);
    expect(b.colorSlot, 1);
    expect(() => fork(l, 'Side', null), throwsA(isA<AppError>()));
    validate([l.json]);
  });

  test('validate rejects broken data', () {
    final l = newLine('Story');
    l.main.json['tasks'] = [
      {'id': 'a', 'title': 't', 'notes': '', 'day': '2026-02-30', 'due': 10, 'priority': 1, 'status': 0, 'rank': 0}
    ];
    expect(() => validate([l.json]), throwsA(isA<AppError>()));
  });

  test('merge keeps edits to different fields and rejects the same field', () {
    final l = newLine('Story');
    final t = editTask(l, l.main, null, {'title': 'Base', 'day': '2026-05-01'}, null);
    final base = [deepCopy(l.json)];

    Json change(Map<String, dynamic> patch) {
      final copy = StoryLine(deepCopy(l.json) as Json);
      editTask(copy, copy.main, copy.main.task(t.id), patch, null);
      return copy.json;
    }

    final merged = mergeStory(base, [change({'title': 'Mine'})], [change({'priority': 0})]);
    final task = StoryLine(merged.first as Json).main.tasks.first;
    expect(task.title, 'Mine');
    expect(task.priority, 0);

    expect(() => mergeStory(base, [change({'title': 'Mine'})], [change({'title': 'Theirs'})]), throwsA(isA<AppError>()));
  });

  test('numbers that arrive as 3.0 are treated as integers', () {
    final v = decodeJson('{"a": 3.0, "b": [1, 2.5]}') as Map;
    expect(v['a'], isA<int>());
    expect(v['b'], [1, 2.5]);
  });

  test('repository addresses are normalized', () {
    expect(repoName('https://github.com/Alex/Daypick-Data.git'), 'alex/daypick-data');
    expect(repoName('git@github.com:alex/x/'), 'alex/x');
    expect(() => repoName('alex/..'), throwsA(isA<AppError>()));
  });
}
