// Port of windows/app/model.cjs. Workspace data stays as plain JSON maps so fields written by the
// Mac app that this app doesn't know about are preserved on every save and merge.
import 'dart:convert';

import 'package:uuid/uuid.dart';

typedef J = Map<String, dynamic>;

const _uuid = Uuid();
String newId() => _uuid.v4();

/// An error whose message is written for the user and is safe to display as-is.
class AppError implements Exception {
  AppError(this.message);
  final String message;
  @override
  String toString() => message;
}

const colors = ['red', 'orange', 'yellow', 'green', 'teal', 'blue', 'purple', 'pink'];

// Which task properties belong to one logical edit. A merge keeps both sides' edits when they touch
// different groups.
const fields = <String, List<String>>{
  'title': ['title'],
  'notes': ['notes'],
  'priority': ['priority'],
  'tags': ['tags'],
  'assignee': ['assignee', 'additionalAssignees'],
  'deadline': ['day', 'due'],
  'position': ['status', 'rank'],
};

const _incompatible = 'The story data is incomplete or in an incompatible format. The operation was stopped.';

void check(bool ok, [String msg = _incompatible]) {
  if (!ok) throw AppError(msg);
}

const _maxSafe = 9007199254740991;
bool isInt(dynamic v) => v is int ? v.abs() <= _maxSafe : false;
bool isNum(dynamic v) => v is num && v.isFinite;
bool text(dynamic s) => s is String && s.trim().isNotEmpty;
dynamic storyID(dynamic line) => line['spaceId'] ?? line['id'];

bool unique(dynamic a) => a is List && a.every(text) && a.toSet().length == a.length;

final _login = RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9_-]{0,99}$');
bool member(dynamic m) => m is Map && isInt(m['id']) && m['id'] > 0 && text(m['login']) && _login.hasMatch(m['login']);

bool tagsOK(dynamic a) =>
    a is List &&
    a.every((t) => t is Map && text(t['name']) && colors.contains(t['color'])) &&
    unique(a.map((t) => (t['name'] as String).trim().toLowerCase()).toList());

String dateKey(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Today plus [offset] days, as yyyy-mm-dd in local time.
String day([int offset = 0]) {
  final n = DateTime.now();
  return dateKey(DateTime.utc(n.year, n.month, n.day + offset));
}

/// Deep structural equality, treating 1 and 1.0 as the same number.
bool same(dynamic a, dynamic b) {
  if (identical(a, b)) return true;
  if (a is Map) {
    if (b is! Map || a.length != b.length) return false;
    for (final k in a.keys) {
      if (!b.containsKey(k) || !same(a[k], b[k])) return false;
    }
    return true;
  }
  if (a is List) {
    if (b is! List || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!same(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

dynamic deepCopy(dynamic v) {
  if (v is Map) return <String, dynamic>{for (final e in v.entries) e.key as String: deepCopy(e.value)};
  if (v is List) return [for (final x in v) deepCopy(x)];
  return v;
}

/// JSON integers that arrive as 3.0 are turned back into 3 so integer checks behave like the other apps.
dynamic normalizeNumbers(dynamic v) {
  if (v is Map) return <String, dynamic>{for (final e in v.entries) e.key as String: normalizeNumbers(e.value)};
  if (v is List) return [for (final x in v) normalizeNumbers(x)];
  if (v is double) {
    check(v.isFinite, 'A value is outside the compatible range. Nothing was changed.');
    if (v == v.truncateToDouble() && v.abs() <= _maxSafe) return v.toInt();
  }
  if (v is int) check(v.abs() <= _maxSafe, 'A value is outside the compatible range. Nothing was changed.');
  return v;
}

dynamic decodeJson(String s) => normalizeNumbers(jsonDecode(s));

List validate(dynamic lines) {
  check(lines is List && lines.isNotEmpty && lines.every((l) => l is Map));
  check(unique(lines.map((l) => l['id']).toList()));
  final stories = <dynamic, dynamic>{};
  final titles = <String>{};
  final ids = lines.map(storyID).toSet();
  for (final l in lines) {
    final id = storyID(l);
    check(text(id) && text(l['name']) && (!stories.containsKey(id) || stories[id] == l['name']));
    stories[id] = l['name'];
    check(!ids.contains(l['id']) || id == l['id'], 'A main line ID conflicts with another story.');
    // '默认主线' is the stored fallback title (Default main line). The Mac app uses the same value.
    final title = jsonEncode([id, l['lineName'] ?? '默认主线']);
    check((!l.containsKey('lineName') || text(l['lineName'])) && !titles.contains(title),
        'The main line name is invalid or duplicated.');
    titles.add(title);
    if (l.containsKey('columns')) {
      final c = l['columns'];
      check(c is List);
      for (var i = 0; i < c.length; i++) {
        final x = c[i];
        check(x is Map && isInt(x['id']) && x['id'] >= 0 && (i >= 3 || x['id'] == i) && text(x['name']));
      }
    }
    if (l.containsKey('columnOrder')) {
      check(l['columnOrder'] is List && (l['columnOrder'] as List).every(isInt));
    }
    final Set statuses = l['columns'] is List ? (l['columns'] as List).map((c) => c['id']).toSet() : {0, 1, 2};
    check([0, 1, 2].every(statuses.contains) && (l['columns'] == null || statuses.length == (l['columns'] as List).length));

    void task(dynamic t) {
      check(t is Map);
      check(text(t['id']) &&
          text(t['title']) &&
          t['notes'] is String &&
          isNum(t['rank']) &&
          statuses.contains(t['status']) &&
          [0, 1, 2].contains(t['priority']) &&
          isInt(t['due']) &&
          t['due'] >= 0 &&
          t['due'] < 1440);
      check(t['day'] is String &&
          (!t.containsKey('createdAt') || (isInt(t['createdAt']) && t['createdAt'] > 0)));
      if (t['day'] != '') {
        final d = t['day'] as String;
        final parsed = RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(d) ? DateTime.tryParse('${d}T00:00:00Z') : null;
        check(parsed != null && dateKey(parsed) == d);
      }
      if (t['tags'] != null) check(tagsOK(t['tags']));
      if (t['assignee'] != null || t['additionalAssignees'] != null) {
        final extra = t['additionalAssignees'];
        check(extra == null || extra is List);
        final people = [t['assignee'], ...(extra ?? [])];
        check(people.every(member) && people.map((m) => m['id']).toSet().length == people.length);
      }
    }

    check(l['branches'] is List &&
        (l['branches'] as List).isNotEmpty &&
        l['branches'][0] is Map &&
        l['branches'][0]['id'] == 'main' &&
        l['history'] is List &&
        l['events'] is List);
    final all = [...l['branches'], ...l['history']];
    check(all.every((b) => b is Map));
    check(unique(all.map((b) => b['id']).toList()) &&
        all.every((b) =>
            text(b['name']) &&
            (!b.containsKey('colorSlot') || (isInt(b['colorSlot']) && b['colorSlot'] > 0))));
    check((l['events'] as List).every((e) => e is Map) && unique((l['events'] as List).map((e) => e['id']).toList()));
    for (final b in l['branches']) {
      for (final a in b['id'] == 'main' ? [b['tasks']] : [b['tasks'], b['base']]) {
        check(a is List && unique(a.map((t) => t is Map ? t['id'] : null).toList()));
        a.forEach(task);
      }
    }
    final branches = all.map((b) => b['id']).toSet();
    final seen = <dynamic>{};
    for (final e in l['events']) {
      check(text(e['title']) && text(e['kind']) && branches.contains(e['branch']));
      if (['root', 'fork'].contains(e['kind'])) {
        check(!seen.contains(e['branch']) && (e['kind'] == 'root' ? e['branch'] == 'main' : seen.contains('main')));
        seen.add(e['branch']);
      } else if (!['merge', 'completed', 'deleted'].contains(e['kind'])) {
        task(e['task']);
      }
      check(seen.contains(e['branch']));
    }
    check(seen.length == branches.length);
  }
  return lines;
}

J line(String name, [String? spaceId, String? lineName]) {
  check(text(name));
  final l = <String, dynamic>{
    'id': newId(),
    'name': name,
    // Stored values shared with the Mac app: the main branch is named '任务' (Tasks) and the root
    // event title starts with '创建故事' (Created story).
    'branches': [
      {'id': 'main', 'name': '任务', 'tasks': []}
    ],
    'history': [],
    'events': [
      {'id': newId(), 'kind': 'root', 'branch': 'main', 'title': '创建故事「$name」'}
    ],
  };
  if (spaceId != null) {
    check(text(lineName));
    l['spaceId'] = spaceId;
    l['lineName'] = lineName;
  }
  return l;
}

// Activity kinds and titles are stored in Chinese so the Mac app can read them: 新增 Added, 编辑 Edited,
// 移至<list> Moved to <list>, 删除 Deleted, 创建支线「name」 Created branch.
J event(J l, J b, String kind, J? t, J? user) {
  final e = <String, dynamic>{
    'id': newId(),
    'branch': b['id'],
    'kind': kind,
    'title': t != null ? t['title'] : '创建支线「${b['name']}」',
  };
  if (t != null) e['task'] = deepCopy(t);
  if (user != null) {
    e['author'] = {
      'github': {'id': user['id'], 'login': user['login']}
    };
  }
  (l['events'] as List).add(e);
  return e;
}

J fork(J l, String name, J? user, [String? parentTaskId]) {
  final branches = l['branches'] as List;
  check(text(name) && !branches.any((b) => b['name'] == name), 'Use a different branch name.');
  final b = <String, dynamic>{
    'id': newId(),
    'name': name,
    'base': [],
    'tasks': [],
    'parallel': true,
    'colorSlot': branches.length + (l['history'] as List).length,
  };
  if (parentTaskId != null) {
    check((branches[0]['tasks'] as List).any((t) => t['id'] == parentTaskId));
    b['parentTaskId'] = parentTaskId;
  }
  branches.add(b);
  event(l, b, 'fork', null, user);
  return b;
}

/// Adds a task ([old] is null) or edits [old] in branch [b]. Returns the resulting task, or [old]
/// itself when nothing changed.
J edit(J l, J b, J? old, Map<String, dynamic> patch, J? user) {
  final now = DateTime.now().millisecondsSinceEpoch;
  final tasks = b['tasks'] as List;
  final J t = old != null
      ? deepCopy(old) as J
      : {
          'id': newId(),
          'title': '',
          'notes': '',
          'day': '',
          'due': 1439,
          'priority': 1,
          'status': 0,
          'rank': 0,
          'createdAt': now,
        };
  if (old != null) {
    check(tasks.any((x) => identical(x, old)) && !((b['base'] as List?)?.any((x) => x['id'] == old['id']) ?? false),
        'Edit inherited tasks on the main line they belong to.');
  }
  for (final k in fields.values.expand((e) => e)) {
    if (patch.containsKey(k)) {
      if (patch[k] == null && ['tags', 'assignee', 'additionalAssignees'].contains(k)) {
        t.remove(k);
      } else {
        t[k] = patch[k];
      }
    }
  }
  check(text(t['title']), 'Enter a task title.');
  check(old != null || (t['day'] is String && (t['day'] as String).isNotEmpty), 'Choose a deadline.');
  if (old == null || old['status'] != t['status']) {
    var lowest = 0.0;
    for (final x in tasks) {
      if (x['status'] == t['status'] && (x['rank'] as num) < lowest) lowest = (x['rank'] as num).toDouble();
    }
    final r = lowest - 1;
    t['rank'] = r == r.truncateToDouble() ? r.toInt() : r;
  }
  if (old != null && same(old, t)) return old;
  final clocks = (b['taskEdits'] ??= <String, dynamic>{}) as Map;
  final changed = <String, dynamic>{};
  if (old != null) {
    if (clocks.containsKey(t['id'])) changed.addAll(Map<String, dynamic>.from(clocks[t['id']] as Map));
    for (final e in fields.entries) {
      if (e.value.any((f) => !same(old[f], t[f]))) changed[e.key] = now;
    }
  } else {
    changed['added'] = now;
  }
  b['taskEdits'] = <String, dynamic>{...clocks, t['id'] as String: changed};
  if (old != null) {
    tasks[tasks.indexWhere((x) => identical(x, old))] = t;
  } else {
    tasks.insert(0, t);
  }
  String kind;
  if (old == null) {
    kind = '新增';
  } else if (t['status'] != old['status']) {
    final cols = l['columns'] as List?;
    final named = cols?.cast<Map>().where((c) => c['id'] == t['status']);
    kind = '移至${(named != null && named.isNotEmpty) ? named.first['name'] : ['待处理', '进行中', '已完成'][t['status'] as int]}';
  } else {
    kind = '编辑';
  }
  event(l, b, kind, t, user);
  return t;
}

/// The workspace a new installation starts with.
J seed() {
  final l = line('Quick Start');
  final b = fork(l, 'Cross-device collaboration', null);
  const examples = <List<dynamic>>[
    [
      'Work across Mac and Windows',
      0,
      0,
      0,
      'Teamwork',
      'orange',
      'Sign in to GitHub on both computers, connect the same repository and enter the same workspace passphrase.',
    ],
    ['Add tags to today’s task', 0, 1, 1, 'Practice', 'blue', 'Open the task details to add several colored tags at once.'],
    ['Drag a card to another list', 1, 0, 1, 'Board', 'teal', 'Drag it to Done, or click the circle on the card.'],
    ['Open Daypick', 2, 0, 2, 'Getting started', 'green', 'Select a branch on the left to see only the tasks on that branch.'],
    [
      'Join a team story from GitHub',
      0,
      2,
      1,
      'Teamwork',
      'purple',
      'Sign in at the top right to see repository invitations. Choose Link Repository, then pick the story to join.',
    ],
  ];
  const due = [1080, 960, 1020, 540, 720];
  for (var i = 0; i < examples.length; i++) {
    final x = examples[i];
    edit(l, i == 4 ? b : (l['branches'] as List)[0] as J, null, {
      'title': x[0],
      'notes': x[6],
      'priority': x[3],
      'status': x[1],
      'day': day(x[2] as int),
      'due': due[i],
      'tags': [
        {'name': x[4], 'color': x[5]}
      ],
    }, null);
  }
  return {
    'lines': [l],
    'links': [],
    'repos': [],
    'account': null,
    'theme': 'light',
    'selected': l['id'],
  };
}

class _Undef {
  const _Undef();
}

const _undef = _Undef();

/// Three-way merge of a story's lines. Keeps fields the app doesn't know about and resolves only
/// changes with an unambiguous common base.
List merge(dynamic base, dynamic local, dynamic remote) {
  Never conflict() => throw AppError(
      'Both sides made incompatible changes. Both copies were kept. Export a backup and review the conflicts.');

  bool isObject(dynamic v) => v is Map;

  dynamic combine(dynamic b, dynamic l, dynamic r, [String key = 'lines']) {
    if (same(l, b) || same(l, r)) return r;
    if (same(r, b)) return l;
    if (b == null || l == null || r == null || identical(b, _undef) || identical(l, _undef) || identical(r, _undef)) {
      if (identical(b, _undef) && [l, r].every(isObject)) {
        b = <String, dynamic>{};
      } else {
        conflict();
      }
    }
    if (b is List) {
      if (!['lines', 'branches', 'tasks', 'history', 'events', 'columns'].contains(key)) conflict();
      if (l is! List || r is! List) conflict();
      final maps = [b, l, r].map((a) => <dynamic, dynamic>{for (final x in a) (x as Map)['id']: x}).toList();
      final order = <dynamic>{...maps[2].keys, ...maps[1].keys};
      final out = [];
      for (final id in order) {
        final old = maps[0][id], left = maps[1][id], right = maps[2][id];
        if (old == null && left != null && right != null && !same(left, right)) conflict();
        dynamic merged;
        if (key == 'tasks' && old != null && left != null && right != null) {
          final o = Map<String, dynamic>.from(right as Map);
          for (final keys in fields.values) {
            bool diff(Map x, Map y) => keys.any((k) => !same(x[k], y[k]));
            if (!diff(left, old)) continue;
            if (diff(right, old) && diff(left, right)) conflict();
            for (final k in keys) {
              if ((left as Map).containsKey(k)) {
                o[k] = left[k];
              } else {
                o.remove(k);
              }
            }
          }
          merged = o;
        } else {
          merged = combine(old ?? _undef, left ?? _undef, right ?? _undef, 'row');
        }
        if (!identical(merged, _undef) && merged != null) out.add(merged);
      }
      return out;
    }
    if (b is! Map || l is! Map || r is! Map) {
      if (isInt(l) && isInt(r) && fields.containsKey(key)) return (l as int) > (r as int) ? l : r;
      conflict();
    }
    final out = <String, dynamic>{};
    for (final k in <String>{...r.keys.cast<String>(), ...l.keys.cast<String>()}) {
      final v = combine(
        b.containsKey(k) ? b[k] : _undef,
        l.containsKey(k) ? l[k] : _undef,
        r.containsKey(k) ? r[k] : _undef,
        k,
      );
      if (!identical(v, _undef)) out[k] = v;
    }
    return out;
  }

  return validate(combine(base, local, remote));
}
