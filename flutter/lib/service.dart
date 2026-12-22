// Port of windows/app/service.cjs: every user action runs here, one at a time, against a copy of the
// state. The copy is validated and saved before it replaces the live state.
import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'github.dart';
import 'model.dart';
import 'sync.dart' as sync;

typedef SaveFn = Future<void> Function(Map<String, dynamic> state);

/// The part of the state the UI may see (no token, no passphrases).
Map<String, dynamic> view(Map<String, dynamic> s) => {
      'lines': s['lines'],
      'selected': s['selected'],
      'theme': s['theme'],
      'user': (s['account'] as Map?)?['user'],
      'repos': [
        for (final r in s['repos'] as List)
          <String, dynamic>{for (final e in (r as Map).entries) if (e.key != 'pass') e.key as String: e.value}
      ],
      'links': [
        for (final k in s['links'] as List)
          {'id': k['id'], 'repo': k['repo'], 'dirty': k['dirty'], 'last': k['last']}
      ],
    };

class Service {
  Service(Map<String, dynamic>? data, this.save, this.clientId, [http.Client? client])
      : state = data ?? seed(),
        client = client ?? http.Client();

  Map<String, dynamic> state;
  final SaveFn save;
  final String clientId;
  final http.Client client;
  Future<void> _queue = Future.value();
  DeviceLogin? _flow;

  Future<Map<String, dynamic>> run(String type, [Map<String, dynamic> p = const {}]) {
    final op = _queue.then((_) => _perform(type, p));
    _queue = op.then((_) {}, onError: (_) {});
    return op;
  }

  Future<Map<String, dynamic>> _perform(String type, Map<String, dynamic> p) async {
    final s = deepCopy(state) as Map<String, dynamic>;
    Future<Map<String, dynamic>> commit([Map<String, dynamic> extra = const {}]) async {
      validate(s['lines']);
      await save(s);
      state = s;
      return {'data': view(s), ...extra};
    }

    final account = s['account'] as Map?;
    final user = account?['user'] as Map<String, dynamic>?;
    GitHub github() => GitHub(account?['token'] as String?, client);
    final requested = p['repo'] != null ? repoName(p['repo']) : null;
    final repos = (s['repos'] as List).cast<Map<String, dynamic>>();
    final links = (s['links'] as List).cast<Map<String, dynamic>>();
    Map<String, dynamic>? connection;
    for (final r in repos) {
      if (r['name'] == requested) connection = r;
    }
    final selected = p['line'] ?? s['selected'];
    final lines = (s['lines'] as List).cast<Map<String, dynamic>>();
    Map<String, dynamic>? found;
    for (final l in lines) {
      if (l['id'] == selected) found = l;
    }
    check(found != null, 'The main line doesn’t exist. Choose again.');
    final l = found!;
    final id = storyID(l);
    final local = lines.where((a) => storyID(a) == id).toList();
    Map<String, dynamic>? linked;
    for (final k in links) {
      if (k['id'] == id) linked = k;
    }

    Future<GitRepo> verify(Map<String, dynamic>? r) async {
      check(r != null, 'Connect a repository first.');
      final repo = github().repo(r!['name']);
      final info = await repo.info();
      check(info['id'] == r['id'] && r['owner'] == user?['id'], 'The repository or account has changed. The operation was stopped.');
      r.addAll(info);
      return repo;
    }

    Future<Map<String, dynamic>> mark() {
      if (linked != null) linked['dirty'] = true;
      return commit({'edited': linked?['id']});
    }

    switch (type) {
      case 'state':
        return {'data': view(s)};
      case 'theme':
        s['theme'] = s['theme'] == 'dark' ? 'light' : 'dark';
        return commit();
      case 'select':
        s['selected'] = l['id'];
        return commit();
      case 'newStory':
      case 'newLine':
        {
          final add = type == 'newLine';
          final name = (p['name'] as String).trim();
          // '默认主线' is the stored fallback title (Default main line).
          if (add) {
            check(!local.any((a) => (a['lineName'] ?? '默认主线') == name), 'The main line name already exists.');
          }
          final a = add ? line(l['name'], id, name) : line(name);
          if (add && l['nameChangedAt'] != null) a['nameChangedAt'] = l['nameChangedAt'];
          lines.add(a);
          s['selected'] = a['id'];
          return add ? mark() : commit();
        }
      case 'fork':
        {
          final branch = fork(l, (p['name'] as String).trim(), user, p['parent'] as String?);
          return {...await mark(), 'branch': branch['id']};
        }
      case 'edit':
      case 'remove':
        {
          final branches = (l['branches'] as List).cast<Map<String, dynamic>>();
          Map<String, dynamic>? b;
          for (final x in branches) {
            if (x['id'] == p['branch']) b = x;
          }
          check(b != null, 'The branch doesn’t exist.');
          Map<String, dynamic>? t;
          for (final x in (b!['tasks'] as List).cast<Map<String, dynamic>>()) {
            if (x['id'] == p['task']) t = x;
          }
          if (p['task'] != null) {
            check(t != null && !((b['base'] as List?)?.any((x) => x['id'] == t!['id']) ?? false), 'This task can’t be edited.');
          }
          if (type == 'remove') {
            check(t != null && p['confirm'] == true);
            (b['tasks'] as List).removeWhere((x) => identical(x, t));
            b['taskEdits'] = {...?(b['taskEdits'] as Map?)?.cast<String, dynamic>(), t!['id'] as String: {'removed': DateTime.now().millisecondsSinceEpoch}};
            (l['events'] as List).add({
              'id': newId(),
              'branch': b['id'],
              'title': t['title'],
              'task': t,
              'kind': '删除', // Stored activity kind: Deleted
              if (user != null) 'author': {'github': user},
            });
          } else {
            final patch = Map<String, dynamic>.from(p['patch'] as Map);
            if (patch.containsKey('assignee') || patch.containsKey('additionalAssignees')) {
              check(linked != null);
              Map<String, dynamic>? r;
              for (final x in repos) {
                if (x['name'] == linked!['repo']) r = x;
              }
              final people = await (await verify(r)).people();
              final chosen = [patch['assignee'], ...((patch['additionalAssignees'] as List?) ?? [])].where((c) => c != null).toList();
              check(chosen.every((c) => people.any((u) => u['id'] == c['id'] && u['login'] == c['login'])),
                  'The collaborators have changed. Choose again.');
              patch['assignee'] = chosen.isNotEmpty ? person(chosen[0]) : null;
              patch['additionalAssignees'] = chosen.length > 1 ? chosen.sublist(1).map(person).toList() : null;
            }
            if (identical(edit(l, b, t, patch, user), t)) return {'data': view(s)};
          }
          return mark();
        }
      case 'login':
        _flow = DeviceLogin(clientId, client);
        return _flow!.start();
      case 'cancelLogin':
        _flow = null;
        return {};
      case 'poll':
        {
          check(_flow != null);
          final result = await _flow!.poll();
          if (result['token'] == null) return result;
          _flow = null;
          final who = await GitHub(result['token'], client).me();
          check(user == null || user['id'] == who['id'], 'The account doesn’t match. Sign out of the original account first.');
          s['account'] = {'token': result['token'], 'user': who};
          return commit();
        }
      case 'logout':
        {
          check(p['confirm'] == true);
          check(!links.any((i) => i['dirty'] == true), 'There are unsynced changes. Sync first, or disconnect to keep a local copy.');
          s['lines'] = lines.where((line) => !links.any((k) => k['id'] == storyID(line))).toList();
          if ((s['lines'] as List).isEmpty) s['lines'] = [line('My Story')];
          s['repos'] = [];
          s['links'] = [];
          s['account'] = null;
          s['selected'] = (s['lines'] as List)[0]['id'];
          return commit();
        }
      case 'invitations':
        return {'items': await github().invitations()};
      case 'answer':
        check(p['confirm'] == true);
        await github().answer(p['id'], requested, p['accept'] == true);
        return {};
      case 'create':
        check(p['confirm'] == true);
        return {'name': await github().create((p['name'] as String).trim())};
      case 'connect':
        {
          check(connection == null, 'This repository is already connected.');
          final repo = github().repo(requested!);
          final info = await repo.info();
          final cat = await sync.catalog(repo, p['pass']);
          if (cat.head.isEmpty) check(p['pass'] == p['repeat'], 'For an empty repository, enter the same passphrase again.');
          repos.add({...info, 'owner': user?['id'], 'pass': p['pass'], 'signatures': sync.names(cat.index)});
          return commit({'repo': info['name']});
        }
      case 'disconnect':
        {
          check(connection != null && p['confirm'] == true);
          s['links'] = links.where((k) => k['repo'] != requested).toList();
          s['repos'] = repos.where((k) => k['name'] != requested).toList();
          return commit();
        }
      case 'catalog':
        {
          final repo = await verify(connection);
          final cat = await sync.catalog(repo, connection!['pass']);
          connection['signatures'] = sync.names(cat.index);
          return commit({
            'items': [for (final x in cat.index['stories']) {'id': x['id'], 'name': x['name']}],
            'head': cat.head,
            'legacy': cat.legacy != null,
          });
        }
      case 'join':
      case 'publish':
        {
          check(p['confirm'] == true);
          final repo = await verify(connection);
          final pass = connection!['pass'] as String;
          final cat = await sync.catalog(repo, pass);
          check(cat.head == p['head'], 'The repository has been updated. Choose the story again.');
          final join = type == 'join';
          final target = join ? p['id'] : id;
          check(!links.any((k) => k['id'] == target), 'This story is already linked.');
          List storyLines;
          if (join) {
            storyLines = await sync.readStory(repo, pass, cat, target);
            final match = lines.where((a) => storyID(a) == target).toList();
            if (match.isNotEmpty) {
              check(same(match, storyLines), 'A local story with the same ID differs from the repository version. Both were kept.');
            } else {
              check(
                !lines.any((a) => storyLines.any((b) => b['id'] == a['id'] || storyID(b) == a['id'] || b['id'] == storyID(a))),
                'Story ID conflict.',
              );
              lines.addAll(storyLines.cast<Map<String, dynamic>>());
            }
            s['selected'] = storyLines[0]['id'];
          } else {
            check(connection['write'] == true && !(cat.index['stories'] as List).any((a) => a['id'] == id),
                'The repository isn’t writable, or the story ID is duplicated.');
            storyLines = local;
            await sync.write(repo, pass, cat, storyLines);
          }
          links.add({
            'id': target,
            'repo': requested,
            'base': deepCopy(storyLines),
            'dirty': false,
            'last': DateTime.now().millisecondsSinceEpoch,
          });
          connection['signatures'] = sync.names(cat.index);
          return commit();
        }
      case 'sync':
        {
          check(linked != null && linked['id'] == p['story'] && linked['repo'] == requested, 'The link has changed. Choose again.');
          final repo = await verify(connection);
          final keep = lines.where((a) => storyID(a) != id).toList();
          final result = await sync.synchronize(repo, connection!['pass'], linked!, local, connection['write'] == true, keep);
          final at = lines.indexOf(local[0]);
          keep.insertAll(at < keep.length ? at : keep.length, result.lines.cast<Map<String, dynamic>>());
          s['lines'] = keep;
          if (!keep.any((a) => a['id'] == s['selected'])) s['selected'] = result.lines[0]['id'];
          connection['signatures'] = result.signatures;
          linked.addAll({'base': deepCopy(result.lines), 'last': DateTime.now().millisecondsSinceEpoch, 'dirty': false});
          return commit();
        }
      case 'people':
        {
          final repo = await verify(connection);
          final people = await repo.people();
          if ((await repo.head()).isNotEmpty) {
            connection!['signatures'] = sync.names((await sync.catalog(repo, connection['pass'])).index);
          }
          return commit({'people': people});
        }
      case 'invite':
        {
          check(p['confirm'] == true);
          await (await verify(connection)).invite((p['login'] as String).trim(), connection!['id']);
          return {};
        }
      case 'signature':
        {
          check(p['confirm'] == true);
          final repo = await verify(connection);
          check(connection!['write'] == true, 'You don’t have write access to the repository.');
          final pass = connection['pass'] as String;
          final cat = await sync.catalog(repo, pass);
          check(cat.head.isNotEmpty, 'Publish a story first.');
          final updated = await sync.write(repo, pass, cat, null, {'id': user!['id'], 'name': (p['name'] as String).trim()});
          connection['signatures'] = sync.names(updated.index);
          return commit();
        }
      case 'import':
        {
          final imported = validate(await sync.open(p['bytes'] as Uint8List, p['pass'] as String)).cast<Map<String, dynamic>>();
          final taken = <dynamic>{for (final a in lines) ...[a['id'], storyID(a)]};
          check(!imported.any((a) => taken.contains(a['id']) || taken.contains(storyID(a))),
              'The backup contains story IDs that already exist on this computer. The import was stopped and nothing was overwritten.');
          lines.addAll(imported);
          s['selected'] = imported[0]['id'];
          return commit();
        }
      default:
        throw AppError('Unsupported action.');
    }
  }
}
