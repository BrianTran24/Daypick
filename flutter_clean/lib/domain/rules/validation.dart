// The rules every workspace must follow. Shared with the Mac and Windows apps: data that breaks a
// rule is never saved or uploaded.
import 'dart:convert';

import '../../core/dates.dart';
import '../../core/errors.dart';
import '../../core/json.dart';
import '../entities/story_line.dart';

const tagColors = ['red', 'orange', 'yellow', 'green', 'teal', 'blue', 'purple', 'pink'];

/// Which task properties belong to one logical edit. A merge keeps both sides' edits when they touch
/// different groups.
const taskFieldGroups = <String, List<String>>{
  'title': ['title'],
  'notes': ['notes'],
  'priority': ['priority'],
  'tags': ['tags'],
  'assignee': ['assignee', 'additionalAssignees'],
  'deadline': ['day', 'due'],
  'position': ['status', 'rank'],
};

final _login = RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9_-]{0,99}$');

/// A valid GitHub account record: {id, login}.
bool isMember(dynamic m) =>
    m is Map && isInt(m['id']) && m['id'] > 0 && isText(m['login']) && _login.hasMatch(m['login']);

bool tagsOK(dynamic a) =>
    a is List &&
    a.every((t) => t is Map && isText(t['name']) && tagColors.contains(t['color'])) &&
    isUniqueText(a.map((t) => (t['name'] as String).trim().toLowerCase()).toList());

/// Checks every story line and returns [lines] unchanged, or throws an [AppError].
List validate(dynamic lines) {
  check(lines is List && lines.isNotEmpty && lines.every((l) => l is Map));
  check(isUniqueText(lines.map((l) => l['id']).toList()));
  final stories = <dynamic, dynamic>{};
  final titles = <String>{};
  final ids = lines.map(storyIdOf).toSet();
  for (final l in lines) {
    final id = storyIdOf(l);
    check(isText(id) && isText(l['name']) && (!stories.containsKey(id) || stories[id] == l['name']));
    stories[id] = l['name'];
    check(!ids.contains(l['id']) || id == l['id'], 'A main line ID conflicts with another story.');
    final title = jsonEncode([id, l['lineName'] ?? StoryLine.defaultLineName]);
    check((!l.containsKey('lineName') || isText(l['lineName'])) && !titles.contains(title),
        'The main line name is invalid or duplicated.');
    titles.add(title);
    if (l.containsKey('columns')) {
      final c = l['columns'];
      check(c is List);
      for (var i = 0; i < c.length; i++) {
        final x = c[i];
        check(x is Map && isInt(x['id']) && x['id'] >= 0 && (i >= 3 || x['id'] == i) && isText(x['name']));
      }
    }
    if (l.containsKey('columnOrder')) {
      check(l['columnOrder'] is List && (l['columnOrder'] as List).every(isInt));
    }
    final Set statuses = l['columns'] is List ? (l['columns'] as List).map((c) => c['id']).toSet() : {0, 1, 2};
    check([0, 1, 2].every(statuses.contains) && (l['columns'] == null || statuses.length == (l['columns'] as List).length));

    void task(dynamic t) {
      check(t is Map);
      check(isText(t['id']) &&
          isText(t['title']) &&
          t['notes'] is String &&
          isNum(t['rank']) &&
          statuses.contains(t['status']) &&
          [0, 1, 2].contains(t['priority']) &&
          isInt(t['due']) &&
          t['due'] >= 0 &&
          t['due'] < 1440);
      check(t['day'] is String && (!t.containsKey('createdAt') || (isInt(t['createdAt']) && t['createdAt'] > 0)));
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
        check(people.every(isMember) && people.map((m) => m['id']).toSet().length == people.length);
      }
    }

    check(l['branches'] is List &&
        (l['branches'] as List).isNotEmpty &&
        l['branches'][0] is Map &&
        l['branches'][0]['id'] == Branch.mainId &&
        l['history'] is List &&
        l['events'] is List);
    final all = [...l['branches'], ...l['history']];
    check(all.every((b) => b is Map));
    check(isUniqueText(all.map((b) => b['id']).toList()) &&
        all.every((b) =>
            isText(b['name']) && (!b.containsKey('colorSlot') || (isInt(b['colorSlot']) && b['colorSlot'] > 0))));
    check((l['events'] as List).every((e) => e is Map) &&
        isUniqueText((l['events'] as List).map((e) => e['id']).toList()));
    for (final b in l['branches']) {
      for (final a in b['id'] == Branch.mainId ? [b['tasks']] : [b['tasks'], b['base']]) {
        check(a is List && isUniqueText(a.map((t) => t is Map ? t['id'] : null).toList()));
        a.forEach(task);
      }
    }
    final branches = all.map((b) => b['id']).toSet();
    final seen = <dynamic>{};
    for (final e in l['events']) {
      check(isText(e['title']) && isText(e['kind']) && branches.contains(e['branch']));
      if (['root', 'fork'].contains(e['kind'])) {
        check(!seen.contains(e['branch']) && (e['kind'] == 'root' ? e['branch'] == Branch.mainId : seen.contains(Branch.mainId)));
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
