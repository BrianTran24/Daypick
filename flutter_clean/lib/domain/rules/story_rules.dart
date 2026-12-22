// How stories, branches and tasks change. Activity kinds and titles are stored in Chinese so the Mac
// app can read them: 新增 Added, 编辑 Edited, 移至<list> Moved to <list>, 删除 Deleted,
// 创建支线「name」 Created branch, 创建故事「name」 Created story.
import '../../core/dates.dart';
import '../../core/errors.dart';
import '../../core/ids.dart';
import '../../core/json.dart';
import '../entities/story_line.dart';
import '../entities/task.dart';
import 'validation.dart';

/// Stored names of the default lists, as the Mac app writes them: To Do, In Progress, Done.
const storedColumnNames = ['待处理', '进行中', '已完成'];

/// The stored name of the main branch ('Tasks').
const mainBranchName = '任务';

/// A new story line. With [spaceId] it becomes another main line of that story.
StoryLine newLine(String name, [String? spaceId, String? lineName]) {
  check(isText(name));
  final l = <String, dynamic>{
    'id': newId(),
    'name': name,
    // Typed as JSON maps: a list inferred as List<Map<String, Object>> would reject later additions.
    'branches': <Json>[
      {'id': Branch.mainId, 'name': mainBranchName, 'tasks': []}
    ],
    'history': [],
    'events': <Json>[
      {'id': newId(), 'kind': 'root', 'branch': Branch.mainId, 'title': '创建故事「$name」'}
    ],
  };
  if (spaceId != null) {
    check(isText(lineName));
    l['spaceId'] = spaceId;
    l['lineName'] = lineName;
  }
  return StoryLine(l);
}

Json _author(Member user) => {
      'github': {'id': user.id, 'login': user.login}
    };

/// Records an activity event on [l]. Without [t] it records the creation of branch [b].
Json addEvent(StoryLine l, Branch b, String kind, Task? t, Member? user) {
  final e = <String, dynamic>{
    'id': newId(),
    'branch': b.id,
    'kind': kind,
    'title': t != null ? t.title : '创建支线「${b.name}」',
  };
  if (t != null) e['task'] = deepCopy(t.json);
  if (user != null) e['author'] = _author(user);
  (l.json['events'] as List).add(e);
  return e;
}

/// Creates a branch of [l] named [name], optionally started from a main-line task.
Branch fork(StoryLine l, String name, Member? user, [String? parentTaskId]) {
  final branches = l.json['branches'] as List;
  check(isText(name) && !branches.any((b) => b['name'] == name), 'Use a different branch name.');
  final b = <String, dynamic>{
    'id': newId(),
    'name': name,
    'base': [],
    'tasks': [],
    'parallel': true,
    'colorSlot': branches.length + (l.json['history'] as List).length,
  };
  if (parentTaskId != null) {
    check(l.main.tasks.any((t) => t.id == parentTaskId));
    b['parentTaskId'] = parentTaskId;
  }
  branches.add(b);
  addEvent(l, Branch(b), 'fork', null, user);
  return Branch(b);
}

/// Adds a task ([old] is null) or edits [old] in branch [b]. Returns the resulting task, or [old]
/// itself when nothing changed.
Task editTask(StoryLine l, Branch b, Task? old, Map<String, dynamic> patch, Member? user) {
  final now = nowMs();
  final tasks = b.json['tasks'] as List;
  final Json t = old != null
      ? deepCopy(old.json) as Json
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
    check(tasks.any((x) => identical(x, old.json)) && !b.inherits(old.id),
        'Edit inherited tasks on the main line they belong to.');
  }
  for (final k in taskFieldGroups.values.expand((e) => e)) {
    if (patch.containsKey(k)) {
      if (patch[k] == null && ['tags', 'assignee', 'additionalAssignees'].contains(k)) {
        t.remove(k);
      } else {
        t[k] = patch[k];
      }
    }
  }
  check(isText(t['title']), 'Enter a task title.');
  check(old != null || (t['day'] is String && (t['day'] as String).isNotEmpty), 'Choose a deadline.');
  if (old == null || old.json['status'] != t['status']) {
    // A task that arrives in a list goes to its top.
    var lowest = 0.0;
    for (final x in tasks) {
      if (x['status'] == t['status'] && (x['rank'] as num) < lowest) lowest = (x['rank'] as num).toDouble();
    }
    final r = lowest - 1;
    t['rank'] = r == r.truncateToDouble() ? r.toInt() : r;
  }
  if (old != null && same(old.json, t)) return old;

  // Per-field edit clocks let the other apps tell which side changed a field last.
  final clocks = (b.json['taskEdits'] ??= <String, dynamic>{}) as Map;
  final changed = <String, dynamic>{};
  if (old != null) {
    if (clocks.containsKey(t['id'])) changed.addAll(Map<String, dynamic>.from(clocks[t['id']] as Map));
    for (final e in taskFieldGroups.entries) {
      if (e.value.any((f) => !same(old.json[f], t[f]))) changed[e.key] = now;
    }
  } else {
    changed['added'] = now;
  }
  b.json['taskEdits'] = <String, dynamic>{...clocks, t['id'] as String: changed};
  if (old != null) {
    tasks[tasks.indexWhere((x) => identical(x, old.json))] = t;
  } else {
    tasks.insert(0, t);
  }
  String kind;
  if (old == null) {
    kind = '新增';
  } else if (t['status'] != old.json['status']) {
    final named = l.columns?.where((c) => c.id == t['status']);
    kind = '移至${(named != null && named.isNotEmpty) ? named.first.name : storedColumnNames[t['status'] as int]}';
  } else {
    kind = '编辑';
  }
  addEvent(l, b, kind, Task(t), user);
  return Task(t);
}

/// Deletes [t] from branch [b] of [l] and records it.
void removeTask(StoryLine l, Branch b, Task t, Member? user) {
  (b.json['tasks'] as List).removeWhere((x) => identical(x, t.json));
  b.json['taskEdits'] = {
    ...?(b.json['taskEdits'] as Map?)?.cast<String, dynamic>(),
    t.id: {'removed': nowMs()},
  };
  (l.json['events'] as List).add({
    'id': newId(),
    'branch': b.id,
    'title': t.title,
    'task': t.json,
    'kind': '删除',
    if (user != null) 'author': {'github': user.json},
  });
}
