// Presentation state: the workspace snapshot, the current selection and filters, busy and toast
// state, and the 30-second auto-sync of edited shared stories. Every change to the workspace goes
// through a use case.
import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../app/use_cases.dart';
import '../../core/dates.dart';
import '../../core/errors.dart';
import '../../domain/entities/catalog.dart';
import '../../domain/entities/github.dart';
import '../../domain/entities/language.dart';
import '../../domain/entities/snapshot.dart';
import '../../domain/entities/story_line.dart';
import '../../domain/entities/task.dart';
import '../../domain/entities/workspace.dart';
import '../../domain/rules/story_rules.dart';
import '../../domain/usecases/tasks/task_use_cases.dart';
import '../../l10n/app_localizations.dart';
import '../l10n/problem_text.dart';
import 'language_controller.dart';
import 'notifications_controller.dart';

enum ViewMode { board, graph, heat, calendar }

/// A task together with the branch that owns it.
class TaskItem {
  TaskItem(this.branch, this.task);
  final Branch branch;
  final Task task;
}

/// A board column as shown: its id and display name.
class ColumnView {
  const ColumnView(this.id, this.name);
  final int id;
  final String name;
}

class WorkspaceController extends ChangeNotifier {
  WorkspaceController(this._u, this.lang, this.notices) : state = _u.watch.current {
    _subscriptions = [
      _u.watch.changes.listen((s) {
        state = s;
        notifyListeners();
      }),
      _u.watch.editedStories.listen(schedule),
    ];
    for (final k in state.links.where((k) => k.dirty)) {
      schedule(k.id);
    }
  }

  final UseCases _u;
  final LanguageController lang;
  final NotificationsController notices;

  /// The app's text in the chosen language.
  AppLocalizations get t => lang.text;
  String get languageCode => lang.code;

  Map<ViewMode, String> get viewTitles => {
        ViewMode.board: t.board,
        ViewMode.graph: t.branches,
        ViewMode.heat: t.heatmap,
        ViewMode.calendar: t.calendar,
      };

  /// By stored priority: 0, 1, 2.
  List<String> get priorityNames => [t.high, t.medium, t.low];
  List<String> get defaultColumnNames => [t.toDo, t.inProgress, t.done];
  late final List<StreamSubscription> _subscriptions;

  WorkspaceSnapshot state;
  ViewMode mode = ViewMode.board;
  String branchId = Branch.mainId;
  String query = '';
  String filter = 'all';
  String _memberFilter = 'all';
  DateTime month = DateTime.now();
  String focusDate = day();
  int busy = 0;
  bool syncing = false;
  String? toastText;
  Timer? _toastTimer;
  final Map<String, Timer> _timers = {};

  /// True while a panel is open; auto-sync waits until it closes.
  bool dialogOpen = false;

  // ---- derived state -------------------------------------------------------------------------

  List<StoryLine> get allLines => state.lines;
  StoryLine get current => allLines.firstWhere((a) => a.id == state.selected, orElse: () => allLines.first);
  List<StoryLine> get storyLines => allLines.where((a) => a.storyId == current.storyId).toList();

  /// One line per story, for the story switcher.
  List<StoryLine> get stories => <dynamic, StoryLine>{for (final l in allLines) l.storyId: l}.values.toList();
  Member? get user => state.user;
  bool get dark => state.dark;
  List<RepoConnection> get repos => state.repos;
  List<StoryLink> get links => state.links;
  StoryLink? get link => state.link(current.storyId);
  RepoConnection? get conn => link == null ? null : state.repo(link!.repo);
  RepoConnection? repo(String name) => state.repo(name);

  List<Branch> get branches => current.branches;
  String get branch => branches.any((b) => b.id == branchId) ? branchId : Branch.mainId;
  Branch get currentBranch => branches.firstWhere((b) => b.id == branch);

  /// Mac workspaces store the default list names in Chinese. Show them in the app's language unless renamed.
  String columnName(BoardColumn c) =>
      (c.nameChangedAt == null && c.id >= 0 && c.id < 3 && storedColumnNames[c.id] == c.name) ? defaultColumnNames[c.id] : c.name;

  List<ColumnView> get columns {
    final raw = current.columns;
    final cols = raw == null
        ? [for (var i = 0; i < 3; i++) ColumnView(i, defaultColumnNames[i])]
        : [for (final c in raw) ColumnView(c.id, columnName(c))];
    final order = current.columnOrder;
    if (order != null) {
      int rank(ColumnView c) {
        final i = order.indexOf(c.id) + 1;
        return i == 0 ? 999 : i;
      }

      cols.sort((a, b) => rank(a).compareTo(rank(b)));
    }
    return cols;
  }

  List<TaskItem> get items {
    final out = <TaskItem>[];
    for (final b in branches) {
      if (branch == Branch.mainId || b.id == branch) {
        for (final t in b.ownTasks) {
          out.add(TaskItem(b, t));
        }
      }
    }
    out.sort((a, b) => a.task.rank.compareTo(b.task.rank));
    return out;
  }

  /// The signature shown for [person], or their @login.
  String who(Member person, [RepoConnection? repo]) {
    final sig = (repo ?? conn)?.signatures['${person.id}'];
    return sig ?? '@${person.login}';
  }

  /// The choices of the member filter: everyone, nobody, then each person with a task shown here.
  Map<String, String> get memberChoices {
    final people = {
      for (final x in items)
        for (final m in x.task.assignees) '${m.id}': who(m)
    }.entries.toList()
      ..sort((a, b) => a.value.toLowerCase().compareTo(b.value.toLowerCase()));
    return {'all': t.allMembers, 'none': t.unassigned, ...Map.fromEntries(people)};
  }

  /// A person's GitHub ID, 'none' for tasks without one, or 'all'. Falls back to 'all' once the
  /// chosen person has no task left here.
  String get memberFilter => memberChoices.containsKey(_memberFilter) ? _memberFilter : 'all';

  List<TaskItem> get visibleItems {
    final q = query.toLowerCase();
    final member = memberFilter;
    return items.where((x) {
      final t = x.task;
      if (filter != 'all' && '${t.priority}' != filter) return false;
      if (member == 'none' && t.assignees.isNotEmpty) return false;
      if (member != 'all' && member != 'none' && !t.assignees.any((m) => '${m.id}' == member)) return false;
      final hay = [
        t.title,
        t.notes,
        ...t.tags.map((k) => k.name),
        if (t.assignee != null) who(t.assignee!),
      ].join(' ').toLowerCase();
      return hay.contains(q);
    }).toList();
  }

  String lineTitle(StoryLine l) => l.lineName ?? t.defaultMainLine;

  // ---- UI state ------------------------------------------------------------------------------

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

  void setMemberFilter(String m) {
    _memberFilter = m;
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

  void _resetFilters() {
    query = '';
    filter = 'all';
    _memberFilter = 'all';
  }

  /// Shows [id] (a branch of the current main line) with the filters cleared.
  void showBranch(String id) {
    branchId = id;
    _resetFilters();
    notifyListeners();
  }

  void toast(String text) {
    _toastTimer?.cancel();
    toastText = text;
    notifyListeners();
    _toastTimer = Timer(const Duration(milliseconds: 3800), hideToast);
  }

  void toastError(Object e) => toast(e is AppError ? problemText(t, e) : t.theActionWasnTCompletedCheck);

  void hideToast() {
    _toastTimer?.cancel();
    toastText = null;
    notifyListeners();
  }

  // ---- running use cases ---------------------------------------------------------------------

  /// Runs [action]. With a [message], shows it and blocks the window until the action ends. Errors
  /// written for the user are rethrown as they are; anything else becomes a generic [AppError].
  Future<T> perform<T>(Future<T> Function() action, {String message = '', bool sync = false}) async {
    if (message.isNotEmpty) {
      busy++;
      if (sync) syncing = true;
      toast(message);
    }
    try {
      final result = await action();
      if (message.isNotEmpty && toastText == message) hideToast();
      return result;
    } on AppError {
      rethrow;
    } catch (_) {
      throw AppError(Problem.theActionWasnTCompletedCheck);
    } finally {
      if (message.isNotEmpty) {
        busy--;
        if (busy == 0) syncing = false;
        notifyListeners();
      }
    }
  }

  /// Syncs a dirty story 30 seconds after its last edit, once nothing else is going on.
  void schedule(String storyId) {
    _timers[storyId]?.cancel();
    _timers[storyId] = Timer(const Duration(seconds: 30), () async {
      final target = state.link(storyId);
      if (target == null || !target.dirty) return;
      if (dialogOpen || busy > 0) {
        schedule(storyId);
        return;
      }
      try {
        await syncStory(target);
      } catch (e) {
        toastError(e);
      }
    });
  }

  // ---- language ------------------------------------------------------------------------------

  /// Shows the app in [offer], downloading it first if it isn't on this computer.
  Future<void> chooseLanguage(LanguageOffer offer) => perform(
        () => lang.choose(offer.code),
        message: lang.isOnDevice(offer.code) ? '' : t.downloadingLanguage(offer.name),
      );

  // ---- workspace -----------------------------------------------------------------------------

  Future<void> toggleTheme() => perform(_u.toggleTheme.call);

  Future<void> changeLine(String lineId, [String branch = Branch.mainId]) {
    branchId = branch;
    _resetFilters();
    return perform(() => _u.selectLine(lineId));
  }

  Future<void> createStory(String name) => perform(() => _u.createStory(name));
  Future<void> createMainLine(String name) => perform(() => _u.createMainLine(name));
  Future<String> createBranch(String name, {String? parentTaskId}) =>
      perform(() => _u.createBranch(name, parentTaskId: parentTaskId));

  // ---- tasks ---------------------------------------------------------------------------------

  Future<void> saveTask({required String branchId, String? taskId, required TaskPatch patch}) => perform(
        () => _u.saveTask(lineId: current.id, branchId: branchId, taskId: taskId, patch: patch),
        message: patch.assignees != null ? t.verifyingAssignees : '',
      );

  Future<void> move(TaskItem x, int status) =>
      perform(() => _u.saveTask(lineId: current.id, branchId: x.branch.id, taskId: x.task.id, patch: TaskPatch.move(status)));

  Future<void> deleteTask(TaskItem x) =>
      perform(() => _u.deleteTask(lineId: current.id, branchId: x.branch.id, taskId: x.task.id));

  // ---- GitHub account ------------------------------------------------------------------------

  Future<DeviceCode> startSignIn() => perform(_u.signIn.start, message: t.gettingASignInCode);
  Future<Duration?> pollSignIn() => perform(_u.signIn.poll);
  Future<void> cancelSignIn() => perform(_u.signIn.cancel);
  Future<void> openDevicePage() => _u.links.open(Uri.parse('https://github.com/login/device'));
  Future<void> signOut() => perform(_u.signOut.call);

  Future<List<Invitation>> invitations() => perform(_u.listInvitations.call, message: t.loadingInvitations);
  Future<void> answerInvitation(Invitation i, {required bool accept}) => perform(
        () => _u.answerInvitation(i, accept: accept),
        message: accept ? t.acceptingInvitation : t.working,
      );

  Future<String> createRepository(String name) => perform(() => _u.createRepository(name), message: t.creatingRepository);

  // ---- repositories and sharing --------------------------------------------------------------

  Future<String> connectRepository(String repo, String pass, String repeat) =>
      perform(() => _u.connectRepository(repo, pass, repeat), message: t.verifyingRepositoryAccess);

  Future<void> disconnectRepository(String repo) => perform(() => _u.disconnectRepository(repo));

  Future<StoryCatalog> loadCatalog(String repo) =>
      perform(() => _u.loadCatalog(repo), message: t.readingTheEncryptedStoryCatalog);

  Future<void> joinStory(String repo, String storyId, String head) {
    showBranch(Branch.mainId);
    return perform(() => _u.joinStory(repo: repo, storyId: storyId, head: head), message: t.decryptingAndJoining);
  }

  Future<void> publishCurrentStory(String repo, String head) =>
      perform(() => _u.publishStory(repo: repo, lineId: current.id, head: head), message: t.publishing);

  Future<void> syncStory(StoryLink target) async {
    final l = allLines.firstWhere((a) => a.storyId == target.id);
    await perform(() => _u.syncStory(storyId: target.id, repo: target.repo), message: t.syncing(l.name), sync: true);
    toast(t.synced(l.name));
  }

  Future<List<Collaborator>> collaborators(String repo) =>
      perform(() => _u.listCollaborators(repo), message: t.loadingCollaborators);

  Future<void> invite(String repo, String login) =>
      perform(() => _u.inviteCollaborator(repo: repo, login: login), message: t.sendingInvitation);

  Future<void> saveSignature(String repo, String name) =>
      perform(() => _u.saveSignature(repo: repo, name: name), message: t.savingSignatureEncrypted);

  // ---- backups -------------------------------------------------------------------------------

  /// Returns false if the user canceled.
  Future<bool> exportBackup(String pass) => perform(() => _u.exportBackup(pass));

  /// Returns false if the user canceled.
  Future<bool> importBackup(String pass) async {
    final Uint8List? bytes = await perform(_u.importBackup.chooseFile);
    if (bytes == null) return false;
    await perform(() => _u.importBackup(bytes, pass), message: t.processingTheEncryptedBackup);
    return true;
  }

  @override
  void dispose() {
    _toastTimer?.cancel();
    for (final t in _timers.values) {
      t.cancel();
    }
    for (final s in _subscriptions) {
      s.cancel();
    }
    super.dispose();
  }
}
