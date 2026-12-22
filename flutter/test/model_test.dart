import 'package:daypick/model.dart';
import 'package:daypick/service.dart';
import 'package:flutter_test/flutter_test.dart';

Service newService(List<Map<String, dynamic>> saved) =>
    Service(null, (s) async => saved.add(deepCopy(s) as Map<String, dynamic>), 'client');

void main() {
  test('the starting workspace is valid and has five tasks', () {
    final s = seed();
    validate(s['lines']);
    final l = (s['lines'] as List).first as Map;
    final total = (l['branches'] as List).fold<int>(0, (n, b) => n + (b['tasks'] as List).length);
    expect(total, 5);
  });

  test('add, edit, move and delete a task through the service', () async {
    final saved = <Map<String, dynamic>>[];
    final svc = newService(saved);
    final l = (svc.state['lines'] as List).first as Map<String, dynamic>;
    final r = await svc.run('edit', {
      'line': l['id'],
      'branch': 'main',
      'patch': {'title': 'Review <img src=x> & notes', 'day': day(), 'tags': [
        {'name': 'Integration', 'color': 'blue'}
      ]},
    });
    final lines = (r['data']['lines'] as List);
    final main = (lines.first['branches'] as List).first as Map;
    final task = (main['tasks'] as List).first as Map;
    expect(task['title'], 'Review <img src=x> & notes');
    expect(task['status'], 0);
    expect(saved, isNotEmpty);

    await svc.run('edit', {
      'line': l['id'],
      'branch': 'main',
      'task': task['id'],
      'patch': {'status': 2},
    });
    final moved = (((svc.state['lines'] as List).first['branches'] as List).first['tasks'] as List).first as Map;
    expect(moved['status'], 2);
    // Stored activity kinds stay in Chinese so the Mac app can read them.
    final events = ((svc.state['lines'] as List).first['events'] as List).cast<Map>();
    expect(events.last['kind'], '移至已完成');

    await svc.run('remove', {'line': l['id'], 'branch': 'main', 'task': task['id'], 'confirm': true});
    final left = (((svc.state['lines'] as List).first['branches'] as List).first['tasks'] as List);
    expect(left.where((t) => t['id'] == task['id']), isEmpty);
  });

  test('a task needs a title and a deadline', () {
    final l = line('Story');
    final main = (l['branches'] as List).first as Map<String, dynamic>;
    expect(() => edit(l, main, null, {'title': ' ', 'day': day()}, null), throwsA(isA<AppError>()));
    expect(() => edit(l, main, null, {'title': 'x'}, null), throwsA(isA<AppError>()));
  });

  test('validate rejects broken data', () {
    final l = line('Story');
    ((l['branches'] as List).first as Map)['tasks'] = [
      {'id': 'a', 'title': 't', 'notes': '', 'day': '2026-02-30', 'due': 10, 'priority': 1, 'status': 0, 'rank': 0}
    ];
    expect(() => validate([l]), throwsA(isA<AppError>()));
  });

  test('merge keeps edits to different fields and rejects the same field', () {
    final l = line('Story');
    final main = (l['branches'] as List).first as Map<String, dynamic>;
    final t = edit(l, main, null, {'title': 'Base', 'day': '2026-05-01'}, null);
    final base = [deepCopy(l)];

    Map<String, dynamic> change(Map<String, dynamic> patch) {
      final copy = deepCopy(l) as Map<String, dynamic>;
      final b = (copy['branches'] as List).first as Map<String, dynamic>;
      final old = (b['tasks'] as List).firstWhere((x) => x['id'] == t['id']) as Map<String, dynamic>;
      edit(copy, b, old, patch, null);
      return copy;
    }

    final merged = merge(base, [change({'title': 'Mine'})], [change({'priority': 0})]);
    final task = ((merged.first['branches'] as List).first['tasks'] as List).first as Map;
    expect(task['title'], 'Mine');
    expect(task['priority'], 0);

    expect(() => merge(base, [change({'title': 'Mine'})], [change({'title': 'Theirs'})]), throwsA(isA<AppError>()));
  });

  test('numbers that arrive as 3.0 are treated as integers', () {
    final v = decodeJson('{"a": 3.0, "b": [1, 2.5]}') as Map;
    expect(v['a'], isA<int>());
    expect(v['b'], [1, 2.5]);
  });
}
