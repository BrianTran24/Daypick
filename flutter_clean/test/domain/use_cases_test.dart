import 'package:daypick/app/dependencies.dart';
import 'package:daypick/app/use_cases.dart';
import 'package:daypick/core/errors.dart';
import 'package:daypick/domain/entities/story_line.dart';
import 'package:daypick/domain/entities/task.dart';
import 'package:daypick/domain/usecases/tasks/task_use_cases.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

const pass = 'a long enough passphrase';
const repo = 'alex/daypick-data';

Future<UseCases> device(MemoryStore store, FakeGitHub github) => 
    buildDependencies(store: store, github: github, backupFiles: NoBackupFiles());

StoryLine selected(UseCases u) {
  final s = u.watch.current;
  return s.lines.firstWhere((l) => l.id == s.selected);
}

Future<void> signIn(UseCases u) async {
  await u.signIn.start();
  while (await u.signIn.poll() != null) {}
}

void main() {
  test('the first launch saves the starting workspace', () async {
    final store = MemoryStore();
    await device(store, FakeGitHub({}));
    expect(store.saves, 1);
    expect(store.saved!['lines'], hasLength(1));
  });

  test('add, edit, move and delete a task', () async {
    final store = MemoryStore();
    final u = await device(store, FakeGitHub({}));
    final l = selected(u);
    await u.saveTask(
      lineId: l.id,
      branchId: 'main',
      patch: TaskPatch(title: 'Review <img src=x> & notes', day: '2026-05-01', tags: [Tag.of('Integration', 'blue')]),
    );
    var task = selected(u).main.tasks.first;
    expect(task.title, 'Review <img src=x> & notes');
    expect(task.status, 0);
    expect(task.tags.single.name, 'Integration');

    await u.saveTask(lineId: l.id, branchId: 'main', taskId: task.id, patch: TaskPatch.move(2));
    task = selected(u).main.task(task.id)!;
    expect(task.status, 2);
    expect(selected(u).events.last['kind'], '移至已完成');

    final saves = store.saves;
    await u.saveTask(lineId: l.id, branchId: 'main', taskId: task.id, patch: TaskPatch.move(2));
    expect(store.saves, saves, reason: 'a change that changes nothing is not saved');

    await u.deleteTask(lineId: l.id, branchId: 'main', taskId: task.id);
    expect(selected(u).main.task(task.id), isNull);
    expect(selected(u).events.last['kind'], '删除');
  });

  test('a failed action leaves the workspace unchanged', () async {
    final store = MemoryStore();
    final u = await device(store, FakeGitHub({}));
    final before = u.watch.current.rawLines;
    store.fail = true;
    await expectLater(u.createStory('Another'), throwsA(isA<AppError>()));
    expect(u.watch.current.rawLines, before);
    store.fail = false;
    await expectLater(u.saveTask(lineId: selected(u).id, branchId: 'main', patch: TaskPatch(title: 'x')), throwsA(isA<AppError>()));
    expect(u.watch.current.rawLines.length, 1);
  });

  test('main lines and branches', () async {
    final u = await device(MemoryStore(), FakeGitHub({}));
    final first = selected(u);
    await u.createMainLine('Second');
    final second = selected(u);
    expect(second.storyId, first.storyId);
    expect(second.lineName, 'Second');
    await expectLater(u.createMainLine('Second'), throwsA(isA<AppError>()));
    final branch = await u.createBranch('Side');
    expect(selected(u).branch(branch)!.name, 'Side');
    await u.selectLine(first.id);
    expect(selected(u).id, first.id);
  });

  test('the secrets never reach the UI snapshot', () async {
    final remote = FakeRepository(repo, FastCipher());
    final u = await device(MemoryStore(), FakeGitHub({repo: remote}));
    await signIn(u);
    await u.connectRepository(repo, pass, pass);
    final s = u.watch.current;
    expect(s.user!.login, 'alex');
    expect(s.repos.single.json.containsKey('pass'), isFalse);
  });

  test('two computers share a story and merge edits to different fields', () async {
    final remote = FakeRepository(repo, FastCipher());
    final github = FakeGitHub({repo: remote});
    final a = await device(MemoryStore(), github);
    final b = await device(MemoryStore(), github);
    final edited = <String>[];
    a.watch.editedStories.listen(edited.add);

    // Computer A publishes its story to an empty repository.
    await signIn(a);
    await expectLater(a.connectRepository(repo, pass, 'different passphrase'), throwsA(isA<AppError>()));
    await a.connectRepository(repo, pass, pass);
    var catalog = await a.loadCatalog(repo);
    expect(catalog.isEmpty, isTrue);
    final story = selected(a);
    await a.publishStory(repo: repo, lineId: story.id, head: catalog.head);
    expect(a.watch.current.link(story.storyId), isNotNull);

    // Computer B joins it.
    await signIn(b);
    await b.connectRepository(repo, pass, '');
    catalog = await b.loadCatalog(repo);
    expect(catalog.stories.single.id, story.storyId);
    await b.joinStory(repo: repo, storyId: story.storyId, head: catalog.head);
    final task = selected(b).main.tasks.first;

    // Each side edits a different field of the same task.
    await a.saveTask(lineId: story.id, branchId: 'main', taskId: task.id, patch: TaskPatch(title: 'Renamed on A'));
    expect(edited, [story.storyId]);
    expect(a.watch.current.link(story.storyId)!.dirty, isTrue);
    await b.saveTask(lineId: story.id, branchId: 'main', taskId: task.id, patch: TaskPatch(priority: 0));

    await a.syncStory(storyId: story.storyId, repo: repo);
    await b.syncStory(storyId: story.storyId, repo: repo);
    await a.syncStory(storyId: story.storyId, repo: repo);
    for (final u in [a, b]) {
      final t = selected(u).main.task(task.id)!;
      expect(t.title, 'Renamed on A');
      expect(t.priority, 0);
      expect(u.watch.current.link(story.storyId)!.dirty, isFalse);
    }

    // The same field on both sides is a conflict; the local copy is kept.
    await a.saveTask(lineId: story.id, branchId: 'main', taskId: task.id, patch: TaskPatch(title: 'A'));
    await b.saveTask(lineId: story.id, branchId: 'main', taskId: task.id, patch: TaskPatch(title: 'B'));
    await a.syncStory(storyId: story.storyId, repo: repo);
    await expectLater(b.syncStory(storyId: story.storyId, repo: repo), throwsA(isA<AppError>()));
    expect(selected(b).main.task(task.id)!.title, 'B');
    expect(b.watch.current.link(story.storyId)!.dirty, isTrue);

    // Signing out with unsynced changes is refused.
    await expectLater(b.signOut(), throwsA(isA<AppError>()));
  });

  test('assignees must be repository collaborators', () async {
    final remote = FakeRepository(repo, FastCipher());
    final u = await device(MemoryStore(), FakeGitHub({repo: remote}));
    await signIn(u);
    await u.connectRepository(repo, pass, pass);
    final story = selected(u);
    await u.publishStory(repo: repo, lineId: story.id, head: (await u.loadCatalog(repo)).head);
    final task = story.main.tasks.first;

    await u.saveTask(
      lineId: story.id,
      branchId: 'main',
      taskId: task.id,
      patch: TaskPatch(assignees: [Member({'id': 8, 'login': 'sam', 'role': 'write'}), Member({'id': 7, 'login': 'alex'})]),
    );
    final t = selected(u).main.task(task.id)!;
    expect(t.assignee!.json, {'id': 8, 'login': 'sam'});
    expect(t.additionalAssignees.single.login, 'alex');

    await expectLater(
      u.saveTask(lineId: story.id, branchId: 'main', taskId: task.id, patch: TaskPatch(assignees: [Member({'id': 99, 'login': 'eve'})])),
      throwsA(isA<AppError>()),
    );
  });

  test('signatures are saved in the catalog', () async {
    final remote = FakeRepository(repo, FastCipher());
    final u = await device(MemoryStore(), FakeGitHub({repo: remote}));
    await signIn(u);
    await u.connectRepository(repo, pass, pass);
    await expectLater(u.saveSignature(repo: repo, name: 'Alex'), throwsA(isA<AppError>()));
    await u.publishStory(repo: repo, lineId: selected(u).id, head: (await u.loadCatalog(repo)).head);
    await u.saveSignature(repo: repo, name: ' Alex ');
    expect(u.watch.current.repo(repo)!.signatures, {'7': 'Alex'});
  });
}
