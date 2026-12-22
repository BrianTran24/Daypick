// Holds the app state shown by the UI: the workspace view returned by [Service], the current
// selection, filters and the 30-second auto-sync timers. Port of the state handling in client.js.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';

import 'model.dart';
import 'service.dart';
import 'storage.dart';
import 'sync.dart' as sync;

enum ViewMode { board, graph, heat, calendar }

const viewTitles = {
  ViewMode.board: 'Board',
  ViewMode.graph: 'Branches',
  ViewMode.heat: 'Heatmap',
  ViewMode.calendar: 'Calendar',
};

const priorityNames = ['High', 'Medium', 'Low'];
const defaultColumns = <Map<String, dynamic>>[
  {'id': 0, 'name': 'To Do'},
  {'id': 1, 'name': 'In Progress'},
  {'id': 2, 'name': 'Done'},
];
// Mac workspaces store the default list names in Chinese. Show them in English unless renamed.
const _storedColumns = ['待处理', '进行中', '已完成'];

/// A task together with the branch that owns it.
class Item {
  Item(this.branch, this.task);
  final Map<String, dynamic> branch;
  final Map<String, dynamic> task;
}

typedef Json = Map<String, dynamic>;

List<Json> ownTasks(Json b) {
  final base = (b['base'] as List?) ?? const [];
  return [
    for (final t in (b['tasks'] as List).cast<Json>())
      if (!base.any((t0) => t0['id'] == t['id'])) t
  ];
}

class AppController extends ChangeNotifier {
  AppController(this.service, this.store);

  final Service service;
  final LocalStore? store;

  late Json state;
  ViewMode mode = ViewMode.board;
  String branchId = 'main';
  String query = '';
  String filter = 'all';
  DateTime month = DateTime.now();
  String focusDate = day();
  int busy = 0;
  bool syncing = false;
  String? toastText;
  Timer? _toastTimer;
  final Map<String, Timer> _timers = {};
  bool dialogOpen = false;

  static Future<AppController> start(String clientId) async {
    final store = await LocalStore.open();
    final data = await store.load();
    final service = Service(data, store.save, clientId);
    if (data == null) await store.save(service.state);
    final c = AppController(service, store);
    await c.run('state');
    for (final k in (c.state['links'] as List).where((k) => k['dirty'] == true)) {
      c.schedule(k['id']);
    }
    return c;
  }

  // ---- derived state -------------------------------------------------------------------------

  List<Json> get allLines => (state['lines'] as List).cast<Json>();
  Json get current => allLines.firstWhere((a) => a['id'] == state['selected'], orElse: () => allLines.first);
  List<Json> get storyLines => allLines.where((a) => storyID(a) == storyID(current)).toList();
  Json? get user => state['user'] as Json?;
  bool get dark => state['theme'] == 'dark';
  Json? get link {
    for (final k in (state['links'] as List).cast<Json>()) {
      if (k['id'] == storyID(current)) return k;
    }
    return null;
  }

  Json? get conn {
    final l = link;
    if (l == null) return null;
    for (final r in (state['repos'] as List).cast<Json>()) {
      if (r['name'] == l['repo']) return r;
    }
    return null;
  }

  List<Json> get branches => (current['branches'] as List).cast<Json>();
  String get branch => branches.any((b) => b['id'] == branchId) ? branchId : 'main';

  String columnName(Json c) => (c['nameChangedAt'] == null && c['id'] is int && c['id'] >= 0 && c['id'] < 3 && _storedColumns[c['id']] == c['name'])
      ? defaultColumns[c['id']]['name'] as String
      : c['name'] as String;

  List<Json> get columns {
    final raw = (current['columns'] as List?)?.cast<Json>() ?? defaultColumns.map((c) => <String, dynamic>{...c}).toList();
    final cols = <Json>[for (final c in raw) <String, dynamic>{...c, 'name': columnName(c)}];
    final order = current['columnOrder'] as List?;
    if (order != null) {
      int rank(Json c) {
        final i = order.indexOf(c['id']) + 1;
        return i == 0 ? 999 : i;
      }

      cols.sort((a, b) => rank(a).compareTo(rank(b)));
    }
    return cols;
  }

  List<Item> get items {
    final out = <Item>[];
    for (final b in branches) {
      if (branch == 'main' || b['id'] == branch) {
        for (final t in ownTasks(b)) {
          out.add(Item(b, t));
        }
      }
    }
    out.sort((a, b) => (a.task['rank'] as num).compareTo(b.task['rank'] as num));
    return out;
  }

  String who(Json person, [Json? repo]) {
    final r = repo ?? conn;
    final sig = (r?['signatures'] as Map?)?['${person['id']}'];
    return sig ?? '@${person['login']}';
  }

  List<Item> get visibleItems {
    final q = query.toLowerCase();
    return items.where((x) {
      final t = x.task;
      if (filter != 'all' && '${t['priority']}' != filter) return false;
      final hay = [
        t['title'],
        t['notes'],
        ...((t['tags'] as List?) ?? []).map((k) => k['name']),
        if (t['assignee'] != null) who(t['assignee']),
      ].join(' ').toLowerCase();
      return hay.contains(q);
    }).toList();
  }

  String lineTitle(Json l) => (l['lineName'] as String?) ?? 'Default main line';

  // ---- UI state setters ----------------------------------------------------------------------

  void setMode(ViewMode m) {
    mode = m;
    notifyListeners();
  }

  void setQuery(String q) {
    query = q;
    notifyListeners();
  }

  void setFilter(String f) {
    filter = f;
    notifyListeners();
  }

  void setMonth(DateTime m) {
    month = m;
    notifyListeners();
  }

  void setFocus(String d) {
    focusDate = d;
    notifyListeners();
  }

  void resetFilters() {
    query = '';
    filter = 'all';
  }

  /// Shows [id] (a branch of the current main line) with the filters cleared.
  void showBranch(String id) {
    branchId = id;
    resetFilters();
    notifyListeners();
  }

  // ---- toast ---------------------------------------------------------------------------------

  void toast(String text) {
    _toastTimer?.cancel();
    toastText = text;
    notifyListeners();
    _toastTimer = Timer(const Duration(milliseconds: 3800), hideToast);
  }

  void hideToast() {
    toastText = null;
    notifyListeners();
  }

  // ---- actions -------------------------------------------------------------------------------

  /// Runs a service action. Errors the service wrote for the user are rethrown as [AppError];
  /// anything else becomes a generic message.
  Future<Json> run(String type, [Json p = const {}, String msg = '']) async {
    if (msg.isNotEmpty) {
      busy++;
      if (type == 'sync') syncing = true;
      toast(msg);
    }
    try {
      final result = await service.run(type, p);
      if (result['data'] != null) {
        state = result['data'] as Json;
        notifyListeners();
      }
      if (result['edited'] != null) schedule(result['edited']);
      if (msg.isNotEmpty && toastText == msg) hideToast();
      return result;
    } on AppError {
      rethrow;
    } catch (_) {
      throw AppError('The action wasn’t completed. Check the data format and your network, then try again.');
    } finally {
      if (msg.isNotEmpty) {
        busy--;
        if (busy == 0) syncing = false;
        notifyListeners();
      }
    }
  }

  /// Syncs a dirty story 30 seconds after its last edit, once nothing else is going on.
  void schedule(String id) {
    _timers[id]?.cancel();
    _timers[id] = Timer(const Duration(seconds: 30), () async {
      final links = (state['links'] as List).cast<Json>().where((k) => k['id'] == id && k['dirty'] == true);
      if (links.isEmpty) return;
      if (dialogOpen || busy > 0) {
        schedule(id);
        return;
      }
      try {
        await syncStory(links.first);
      } catch (e) {
        toast(e.toString());
      }
    });
  }

  Future<void> syncStory(Json target) async {
    final l = allLines.firstWhere((a) => storyID(a) == target['id']);
    await run('sync', {'story': target['id'], 'line': l['id'], 'repo': target['repo']}, 'Syncing “${l['name']}”…');
    toast('“${l['name']}” synced');
  }

  Future<void> changeLine(String id, [String b = 'main']) async {
    branchId = b;
    resetFilters();
    await run('select', {'line': id});
  }

  Future<void> move(Item x, int status) =>
      run('edit', {'line': current['id'], 'branch': x.branch['id'], 'task': x.task['id'], 'patch': {'status': status}});

  Future<void> openDevicePage() async {
    await launchUrl(Uri.parse('https://github.com/login/device'), mode: LaunchMode.externalApplication);
  }

  /// Exports every story as an encrypted backup. Returns false if the user canceled.
  Future<bool> exportBackup(String pass) async {
    final bytes = await sync.seal(state['lines'], pass);
    final name = 'Daypick-${day()}.enc';
    final target = await getSaveLocation(
      suggestedName: name,
      acceptedTypeGroups: const [XTypeGroup(label: 'Daypick Encrypted Backup', extensions: ['enc'])],
    );
    if (target == null) return false;
    try {
      await File(target.path).writeAsBytes(bytes, flush: true);
    } catch (_) {
      throw AppError('Save failed. Check disk space and write permissions.');
    }
    return true;
  }

  /// Imports an encrypted backup chosen by the user. Returns false if the user canceled.
  Future<bool> importBackup(String pass) async {
    final file = await openFile(
      acceptedTypeGroups: const [XTypeGroup(label: 'Daypick Encrypted Backup', extensions: ['enc'])],
    );
    if (file == null) return false;
    check(await file.length() <= 33554432, 'The backup exceeds 32 MB.');
    final Uint8List bytes = await file.readAsBytes();
    await run('import', {'pass': pass, 'bytes': bytes}, 'Processing the encrypted backup…');
    return true;
  }

  @override
  void dispose() {
    _toastTimer?.cancel();
    for (final t in _timers.values) {
      t.cancel();
    }
    super.dispose();
  }
}
