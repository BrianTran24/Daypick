import { test } from "node:test";
import assert from "node:assert/strict";
import { run } from "../macos/Domain.js";
import { columnsFor } from "../src/columns.js";
import { project, blank, withBranch, record, seed } from "../src/model.js";
import { validate } from "../src/validate.js";
import { seal, unseal } from "../src/vault.js";

function client(repos) {
  let state = JSON.stringify({ repos });
  const act = (action, args = {}) => {
    const result = run(
      state,
      JSON.stringify({ action, today: "2026-12-14", priority: 1, ...args }),
    );
    if (action !== "timeline") state = result;
    return JSON.parse(result);
  };
  act("load");
  return act;
}

test("task authors are independent of assignees, including overview and bulk changes", () => {
  const repo = project("团队", [blank("旧记录")]);
  const act = client([repo]);
  const author = { github: { id: 101, login: "writer" } };
  const assignee = { id: 102, login: "designer" };
  const local = { localName: "本机编辑" };
  act("branch", { name: "支线" });
  const initial = act("new", { name: "设计交接", column: 1, day: "2027-01-01", assignee, author }).repos[0];
  const created = initial.events.at(-1);
  const { id } = created.task;
  assert.deepEqual(created.task.assignee, assignee);
  assert.deepEqual(created.author, author);
  act("select", { repo: repo.id });
  const edited = { id, name: "新版交接", day: "2027-01-01", due: 1439, notes: "", author: local };
  const saved = act("edit", edited).repos[0];
  assert.deepEqual(saved.branches[1].tasks[0].assignee, assignee);
  assert.deepEqual(saved.events.at(-1).author, local);
  assert.deepEqual(act("edit", { ...edited, author }).repos[0], saved);
  const clear = act("edit", { ...edited, assignee: null }).repos[0];
  assert.equal(clear.events.at(-1).task.assignee, undefined);
  assert.equal(clear.branches[1].tasks[0].assignee, undefined);
  act("edit", { ...edited, assignee });
  for (const [action, fields] of [
    ["move", { status: 0 }],
    ["schedule", { day: "2027-02-01", due: 300 }],
  ]) {
    const event = act(action, { id, author, ...fields }).repos[0].events.at(-1);
    assert.deepEqual(event.author, author);
    assert.deepEqual(event.task.assignee, assignee);
    assert.equal(event.branch, created.branch);
  }
  const closed = act("completed", { repo: repo.id, id: created.branch, all: true, author: local }).repos[0];
  assert.deepEqual(closed.events.slice(-2).map((e) => e.author), [local, local]);
  assert.deepEqual(closed.events.at(-2).task.assignee, assignee);
  assert.deepEqual(closed.events.slice(0, initial.events.length), initial.events);
  assert.deepEqual(closed.events.slice(0, repo.events.length), repo.events);
  const removed = act("remove", { id: repo.branches[0].tasks[0].id, author }).repos[0];
  assert.deepEqual(removed.events.at(-1).author, author);
  assert.equal(removed.events[1].author, undefined);
  validate([removed]);
});

test("invalid member and author payloads are rejected on write and import", () => {
  const act = client([project("测试")]);
  const member = { id: 4, login: "person" };
  const fields = { name: "有效任务", day: "2027-01-01", assignee: member, author: { github: member } };
  const before = act("new", fields);
  for (const assignee of [{ ...member, id: 0 }, { ...member, login: "invalid/name" }, "name"]) {
    assert.throws(() => act("new", { ...fields, assignee }), /负责人/);
    const repos = structuredClone(before.repos);
    repos[0].branches[0].tasks[0].assignee = assignee;
    assert.throws(() => validate(repos), /工作区/);
  }
  for (const author of [null, { localName: " " }, { github: member, localName: "冲突" },
    { github: { ...member, token: "unexpected" } }, { localName: "a\nb" }]) {
    assert.throws(() => act("new", { ...fields, author }), /更新人/);
    const repos = structuredClone(before.repos);
    repos[0].events.at(-1).author = author;
    assert.throws(() => validate(repos), /工作区/);
  }
  assert.deepEqual(act("load"), before);
});

test("column entry adds one event at the top of the destination board", () => {
  const repo = project("故事");
  const act = client([repo]);
  const line = act("branch", { name: "探索" }).repos[0];
  const [main, branch] = line.branches;
  const create = (column, branchId, name) =>
    act("new", {
      name, column, day: "2027-01-01",
      destination: { repoId: repo.id, branchId },
    }).repos[0];
  for (const column of [0, 1, 2]) {
    const first = create(column, branch.id, "支线第一张");
    const next = create(column, branch.id, "支线第二张");
    const top = next.branches[1].tasks[0];
    assert.equal(top.status, column);
    assert.ok(top.rank < first.branches[1].tasks[0].rank);
    const overview = create(column, main.id, "主线卡片");
    const task = overview.branches[0].tasks[0];
    assert.equal(task.status, column);
    assert.ok(task.rank < top.rank);
    assert.deepEqual(overview.branches[1], next.branches[1]);
    assert.equal(overview.events.length, next.events.length + 1);
    const event = overview.events.at(-1);
    assert.equal(event.kind, "新增");
    assert.equal(event.branch, main.id);
    assert.deepEqual(event.task, task);
  }
  const before = act("load");
  for (const column of [-1, 3, 1.5, "1"]) {
    assert.throws(() => create(column, main.id, "无效列"), /看板列/);
    assert.deepEqual(act("load"), before);
  }
});

test("creation requires a valid deadline without changing existing undated tasks", () => {
  const repo = project("故事", [blank("旧任务")]);
  const act = client([repo]);
  const initial = act("load");
  for (const args of [
    { name: "缺少日期" },
    { name: "空日期 P1 // 备注", day: "", due: 1439 },
    { name: "无效日期", day: "2027-02-29" },
    { name: "无效时刻", day: "2027-01-01", due: 1440 },
  ]) {
    assert.throws(() => act("new", args), /截止时间/);
    assert.deepEqual(act("load"), initial);
  }
  for (const [args, expectedDay, expectedDue] of [
    [{ name: "今天零点 00:00" }, "2026-12-14", 0],
    [{ name: "明日截止 明天" }, "2026-12-15", 1439],
    [{ name: "日历 17:30", day: "2028-02-29" }, "2028-02-29", 1050],
    [{ name: "手选", day: "2028-02-29", due: 0 }, "2028-02-29", 0],
  ]) {
    const tasks = act("new", args).repos[0].branches[0].tasks;
    assert.equal(tasks[0].day, expectedDay);
    assert.equal(tasks[0].due, expectedDue);
    assert.equal(tasks[0].status, 0);
    assert.deepEqual(tasks.at(-1), repo.branches[0].tasks[0]);
  }
});

test("parallel branch waits for its first task and never inherits or changes main", (t) => {
  const main = project("故事", [blank("原始任务")]);
  const act = client([main]);
  const start = act("branch", { name: "探索" });
  const id = start.selection.branchId;
  assert.deepEqual(start.repos[0].branches[1].tasks, []);
  const lane = () => act("timeline").rows.find((row) => row.id === id);
  assert.equal(lane().forkKey, null);
  const clock = t.mock.method(Date, "now", () => 100000);
  const after = act("new", { name: "调研 明天 P1" });
  const first = after.repos[0].branches[1].tasks[0];
  assert.equal(first.createdAt, 100000);
  clock.mock.mockImplementation(() => 200000);
  act("new", { name: "复盘", day: "2026-12-15" });
  act("schedule", { id: first.id, day: "2027-10-03", due: 500 });
  act("move", { id: first.id, status: 1 });
  assert.equal(lane().forkKey, "100000");
  assert.equal(lane().slots["100000"][0].status, 1);
  const removed = act("remove", { id: first.id });
  assert.deepEqual(removed.repos[0].branches[0], main.branches[0]);
  assert.deepEqual(Object.keys(lane().slots), ["200000"]);
  assert.equal(lane().forkKey, "100000");
  assert.ok(act("timeline").dates.includes("100000"));
  act("completed", { all: true });
  assert.equal(lane().forkKey, "100000");
});

test("sidebar actions target the indicated branch without navigating away", () => {
  const main = project("故事"), other = project("另一故事");
  const act = client([main, other]);
  const selected = act("branch", { name: "当前支线" }).selection;
  const sibling = act("branch", { name: "同级支线" }).selection.branchId;
  const line = act("newLine", { space: main.id, name: "主线二" }).selection.repoId;
  const id = act("branch", { name: "其他支线" }).selection.branchId;
  act("new", { name: "待办", day: "2026-12-15" });
  const before = act("select", { repo: main.id, branch: selected.branchId });
  assert.throws(() => act("deleted", { repo: main.id, all: false }));
  assert.throws(() => act("deleted", { repo: main.id, id, all: false }));
  assert.throws(() => act("deleted", { repo: other.id, id, all: false }), /当前故事/);
  assert.throws(() => act("completed", { repo: line, id, all: false }), /未完成/);
  const moved = act("moveBranch", { repo: line, id, target: main.id });
  assert.deepEqual(moved.selection, selected);
  assert.equal(moved.repos[0].branches.at(-1).id, id);
  assert.throws(() => act("deleted", { repo: line, id, all: false }));
  const archived = act("completed", { repo: main.id, id, all: true });
  assert.deepEqual(archived.selection, selected);
  assert.equal(archived.repos[0].history[0].tasks[0].status, 2);
  const deleted = act("deleted", { repo: main.id, id: sibling, all: false });
  assert.deepEqual(deleted.selection, selected);
  assert.equal(deleted.repos[0].history[0].id, sibling);
  assert.deepEqual(deleted.repos[0].branches[1], before.repos[0].branches[1]);
  const active = act("moveBranch", { repo: main.id, id: selected.branchId, target: line });
  assert.deepEqual(active.selection, { repoId: line, branchId: selected.branchId });
});

test("grouping, naming, moving and removing stories keep unrelated data intact", async () => {
  const a = project("故事 A"),
    b = project("故事 B");
  let act = client([a, b]);
  const next = act("newLine", { space: a.id, name: "主线二" });
  const target = next.selection.repoId;
  assert.equal(next.repos[2].spaceId, a.id);
  assert.throws(
    () => act("newLine", { space: a.id, name: "主线二" }),
    /已存在/,
  );
  const fork = act("branch", { name: "支线 A" }).selection.branchId;
  act("new", { name: "任务 A", day: "2026-12-15" });
  assert.throws(() => act("moveBranch", { id: fork, target: b.id }));
  const moved = act("moveBranch", { id: fork, target: a.id });
  assert.equal(moved.repos[0].branches[1].tasks[0].title, "任务 A");
  assert.equal(moved.repos[2].branches.length, 1);
  assert.throws(() => act("renameSpace", { space: a.id, name: b.name }));
  const changed = act("renameSpace", { space: a.id, name: "更新故事" });
  assert.deepEqual(
    changed.repos.map((r) => r.name),
    ["更新故事", b.name, "更新故事"],
  );
  const password = "test-story-backup";
  const restored = validate(
    await unseal(await seal(changed.repos, password), password),
  );
  assert.deepEqual(restored, changed.repos);
  act = client(restored);
  const deleted = act("deleteSpace", { space: a.id });
  assert.deepEqual(deleted.repos, [b]);
  assert.equal(deleted.selection.repoId, b.id);
  const empty = act("deleteSpace", { space: b.id });
  assert.equal(empty.repos.length, 1);
  assert.equal(empty.repos[0].branches[0].tasks.length, 0);
});

test("legacy times stay unknown, even with a known deadline", () => {
  let r = withBranch(project("旧数据"), "旧支线");
  r = record(r, r.branches[1].id, blank("旧任务", "2027-05-01"));
  delete r.events.at(-1).task.createdAt;
  const act = client([r]);
  const graph = act("timeline");
  assert.deepEqual(graph.dates, ["unknown"]);
  assert.equal(graph.rows.find((row) => row.index === 1).forkKey, "unknown");
});

test("tag metadata is optional, checked on writes and preserved in encrypted history", async () => {
  const repo = project("标签测试", [blank("旧任务")]);
  const act = client([repo]);
  const tags = [
    { name: "设计", color: "orange" },
    { name: "Review", color: "purple" },
  ];
  const args = { name: "标记任务", day: "2026-12-15", tags };
  const original = act("new", args).repos[0];
  const task = original.branches[0].tasks[0];
  assert.deepEqual(task.tags, tags);
  assert.deepEqual(original.branches[0].tasks[1], repo.branches[0].tasks[0]);
  for (const invalid of [
    null,
    [{ name: " ", color: "red" }],
    [{ name: "设计", color: "unknown" }],
    [...tags, { name: "review", color: "red" }],
  ]) {
    assert.throws(() => act("new", { ...args, tags: invalid }), /标签/);
    const damaged = structuredClone(original);
    damaged.events.at(-1).task.tags = invalid;
    assert.throws(() => validate([damaged]));
  }
  const after = act("edit", { ...task, name: task.title, tags: [] });
  assert.equal(after.repos[0].branches[0].tasks[0].tags, undefined);
  assert.deepEqual(after.repos[0].events.at(-2).task.tags, tags);
  const pass = "composer-tag-export";
  const restored = validate(await unseal(await seal(after.repos, pass), pass));
  assert.deepEqual(restored, after.repos);
});

import { branchTasks, branchView } from "../src/branchView.js";
import { timeline } from "../src/timeline.js";
import { layout } from "../src/graphLayout.js";
import { integrate, parallelBranch } from "../src/model.js";

test("selected branch hides inherited copies and unrelated tasks across detail views", () => {
  const mainTask = { ...blank("同名"), createdAt: 1000 };
  let r = withBranch(project("选择范围", [mainTask]), "旧支线");
  const id = r.branches[1].id;
  r = record(r, id, { ...mainTask, status: 2 });
  r = parallelBranch(r, "第二条支线");
  r = record(r, r.branches[2].id, { ...blank("其他"), createdAt: 3000 });
  const detail = (branchId) =>
    JSON.parse(
      run(
        JSON.stringify({ repos: [r], selection: { repoId: r.id, branchId } }),
        JSON.stringify({ action: "branchDetail" }),
      ),
    );
  assert.deepEqual(branchTasks(r.branches[1]), []);
  assert.deepEqual(detail(id).timeline.dates, []);
  const own = { ...blank("同名"), createdAt: 2000 };
  r = record(r, id, own);
  const before = structuredClone(r);
  const [main, branch, sibling] = r.branches;
  const ids = (b) => branchTasks(b).map((t) => t.id);
  assert.deepEqual(ids(main), [mainTask.id]);
  assert.deepEqual(ids(branch), [own.id]);
  assert.equal(ids(sibling).length, 1);
  for (const b of r.branches) {
    const view = branchView(r, b);
    const graph = detail(b.id);
    const tasks = graph.timeline.rows.flatMap((row) => Object.values(row.slots).flat());
    assert.deepEqual(tasks.map((t) => t.id), ids(b));
    assert.deepEqual(graph.timeline.dates, [String(tasks[0].createdAt)]);
    assert.ok(graph.events.every((e) => e.branch === b.id && (!e.task || ids(b).includes(e.task.id))));
    const web = timeline(view.timeline, "2026-12-14");
    const cards = web.rows.flatMap((row) => [...row.slots.values()].flat());
    assert.deepEqual(cards.map((e) => e.task.id), ids(b));
  }
  assert.deepEqual(r, before);
  r = integrate(r, branch, {});
  assert.deepEqual(branchTasks(r.branches[0]).map((t) => t.id), [mainTask.id, own.id]);
  assert.equal(r.branches[0].tasks[0].status, 2);
  const { events } = branchView(r, r.branches[0]);
  const graph = layout({ ...r, events });
  assert.ok(graph.nodes.every((n) => Number.isFinite(n.x) && n.ref.id === "main"));
  assert.ok(graph.edges.every((e) => e.from !== e.to));
});

import { lineView, taskScope } from "../src/branchView.js";
import { moveCard, ordered } from "../src/model.js";

test("main overview unites independent tasks and history of only its own line", () => {
  const root = { ...blank("同名"), createdAt: 1000 };
  let line = withBranch(project("故事", [root]), "旧支线");
  const old = line.branches[1].id;
  line = record(line, old, { ...root, status: 2 });
  const one = { ...blank("同名"), createdAt: 2000 };
  line = record(line, old, one);
  line = parallelBranch(line, "另一支线");
  const other = line.branches[2].id;
  const two = { ...blank("另一任务"), createdAt: 3000 };
  line = record(line, other, two);
  const separate = { ...project("故事", [blank("独立主线")]), spaceId: line.id, lineName: "独立主线" };
  const selected = { repoId: line.id, branchId: "main" };
  let state = { repos: [line, separate], selection: selected };
  const read = (action, args = {}) =>
    JSON.parse(run(JSON.stringify(state), JSON.stringify({ action, ...args })));
  const scope = taskScope(line, line.branches[0]);
  assert.deepEqual(scope.tasks.map((t) => t.id), [root.id, one.id, two.id]);
  assert.deepEqual([...scope.owners.values()].map((b) => b.id), ["main", old, other]);
  assert.deepEqual(taskScope(line, line.branches[1]).tasks.map((t) => t.id), [one.id]);
  const detail = read("lineDetail");
  assert.deepEqual(detail.timeline.dates, ["1000", "2000", "3000"]);
  assert.equal(detail.timeline.rows.length, 3);
  assert.deepEqual(detail.events.filter((e) => e.task).map((e) => e.task.id), [two.id, one.id, root.id]);
  const web = timeline(lineView(line).timeline, "2026-12-14");
  const entries = web.rows.flatMap((row) => [...row.slots.values()].flat());
  assert.deepEqual(entries.map((e) => e.task.id).sort(), [root.id, one.id, two.id].sort());
  const originalMain = structuredClone(line.branches[0]);
  const originalSibling = structuredClone(line.branches[2]);
  for (const [action, fields] of [
    ["edit", { name: "改名", notes: "备注", day: "", due: 1439, priority: 1 }],
    ["move", { status: 1 }],
    ["schedule", { day: "2026-12-16", due: 960 }],
    ["remove", {}],
  ]) {
    state = read(action, { id: one.id, ...fields });
    const current = state.repos[0];
    assert.deepEqual(state.selection, selected);
    assert.deepEqual(state.repos[1], separate);
    assert.deepEqual(current.branches[0], originalMain);
    assert.deepEqual(current.branches[2], originalSibling);
    assert.equal(current.events.at(-1).branch, old);
    const task = current.branches[1].tasks.find((t) => t.id === one.id);
    if (action === "remove") assert.equal(task, undefined);
    else {
      assert.equal(task.title, "改名");
      if (action !== "edit") assert.equal(task.status, 1);
      if (action === "schedule") assert.equal(task.day, "2026-12-16");
    }
  }
  assert.throws(() => read("remove", { id: separate.branches[0].tasks[0].id }), /任务已变更/);
  const moved = read("moveBranch", { id: other, target: separate.id });
  const [from, to] = moved.repos;
  assert.deepEqual(taskScope(from, from.branches[0]).tasks.map((t) => t.id), [root.id]);
  assert.equal(taskScope(to, to.branches[0]).owners.get(two.id).id, other);
});

test("main overview can drop between equally ranked branches without editing fork copies", () => {
  const root = blank("主线");
  let line = withBranch(project("故事", [root]), "旧支线");
  const a = line.branches[1].id;
  const first = blank("A");
  line = record(line, a, first);
  line = parallelBranch(line, "另一支线");
  const b = line.branches[2].id;
  const second = blank("B");
  line = record(line, b, second);
  const source = taskScope(line, line.branches[0]);
  const target = source.tasks.find((t) => t.id === first.id);
  const moved = moveCard(line, a, target, 0, second.id, source);
  assert.deepEqual(ordered(taskScope(moved, moved.branches[0]).tasks, 0).map((t) => t.id),
    [root.id, first.id, second.id]);
  assert.deepEqual(moved.branches[1].base, [root]);
  assert.deepEqual(moved.branches[1].tasks.find((t) => t.id === root.id), root);
  assert.equal(moved.events.at(-1).branch, a);
});

import { branchColor, branchSlots } from "../src/branchColors.js";
import { geometry } from "../src/timeline.js";
import { closeBranch } from "../src/model.js";

test("a solo branch is one straight track in its overview color, even on legacy workspaces", () => {
  let line = project("颜色和轨道", [blank("主线任务")]);
  for (let i = 1; i <= 7; i++) line = parallelBranch(line, "支线 " + i);
  const second = line.branches[2];
  line = record(line, second.id, blank("任务 A"));
  line = record(line, second.id, blank("任务 B"));
  // Simulate a saved workspace from before colors were persisted.
  for (const b of line.branches) delete b.colorSlot;
  const initial = structuredClone(line);
  const read = (branchId, action) => JSON.parse(run(
    JSON.stringify({ repos: [line], selection: { repoId: line.id, branchId } }),
    JSON.stringify({ action }),
  ));
  const plot = (view) => geometry(timeline(view.timeline, "2026-12-14"), 900, 520).tracks;
  const overview = plot(lineView(line));
  const native = read("main", "lineDetail").timeline;
  assert.equal(new Set(overview.map((r) => branchColor(r.colorSlot))).size, 8);
  for (const b of line.branches.slice(1)) {
    const track = overview.find((r) => r.ref.id === b.id);
    assert.match(track.path, /C/);
    const view = branchView(line, b);
    const tracks = plot(view);
    assert.equal(tracks.length, 1);
    const [solo] = tracks;
    assert.equal(solo.ref.id, b.id);
    assert.equal(solo.colorSlot, track.colorSlot);
    assert.equal(solo.from, undefined);
    assert.match(solo.path, /^M0 [\d.]+ H[\d.]+$/);
    const { rows } = read(b.id, "branchDetail").timeline;
    assert.equal(rows.length, 1);
    assert.equal(rows[0].id, b.id);
    assert.equal(rows[0].index, 0);
    assert.equal(rows[0].name, b.name);
    assert.equal(rows[0].colorSlot, track.colorSlot);
    assert.equal(rows[0].colorSlot, native.rows.find((r) => r.id === b.id).colorSlot);
    const history = layout({ ...line, events: view.events });
    assert.ok(history.nodes.every((n) => n.lane === 0 && n.color === branchColor(track.colorSlot)));
    assert.ok(history.edges.every((e) => e.from.x === e.to.x && e.color === branchColor(track.colorSlot)));
    if (b.id === second.id) assert.equal(history.edges.length, 2);
  }
  assert.deepEqual(line, initial);
  const after = closeBranch(line, line.branches[1].id, "completed", true);
  assert.equal(branchSlots(after).get(second.id), 2);
  assert.equal(branchSlots(after).get(line.branches[1].id), 1);
  const next = parallelBranch(after, "新增");
  assert.equal(next.branches.at(-1).colorSlot, 8);
  assert.deepEqual(validate([JSON.parse(JSON.stringify(next))]), [next]);
});

test("a branch keeps its color after changing main lines and reloading", () => {
  const line = project("故事");
  const act = client([line]);
  const a = act("branch", { name: "支线 A" }).repos[0].branches[1];
  const target = act("newLine", { space: line.id, name: "第二主线" }).selection.repoId;
  const b = act("branch", { name: "支线 B" }).repos[1].branches[1];
  assert.notEqual(a.colorSlot, b.colorSlot);
  act("select", { repo: line.id, branch: a.id });
  const moved = act("moveBranch", { id: a.id, target });
  const reloaded = client(moved.repos);
  reloaded("select", { repo: target });
  const colors = new Map(reloaded("timeline").rows.map((r) => [r.id, r.colorSlot]));
  assert.equal(colors.get(a.id), a.colorSlot);
  assert.equal(colors.get(b.id), b.colorSlot);
});

test("initial tasks have creation times and edits preserve them", (t) => {
  const clock = t.mock.method(Date, "now", () => 100000);
  for (const repo of seed("2026-12-15", parallelBranch)) {
    for (const b of repo.branches)
      for (const task of b.tasks) assert.equal(task.createdAt, 100000);
  }
  const task = blank("方案");
  const repo = project("计划", [task]);
  clock.mock.mockImplementation(() => 200000);
  const edit = { ...task, title: "新方案" };
  delete edit.createdAt;
  const updated = record(repo, "main", edit);
  assert.equal(updated.branches[0].tasks[0].createdAt, 100000);
  assert.equal(updated.events.at(-1).task.createdAt, 100000);
  assert.equal(updated.events.at(-1).task.title, "新方案");
});

test("creation graph recovers snapshot timestamps and keeps simultaneous tasks in add order", () => {
  let r = project("计划");
  for (const title of ["第一项", "第二项"]) {
    r = record(r, "main", { ...blank(title), createdAt: 100000 });
  }
  const latest = structuredClone(r.branches[0].tasks[0]);
  latest.title = "第二项已编辑";
  delete latest.createdAt;
  r.branches[0].tasks[0] = latest;
  r.events.push({ ...r.events.at(-1), id: crypto.randomUUID(), kind: "编辑", task: latest });
  const graph = client([r])("timeline");
  assert.deepEqual(graph.dates, ["100000"]);
  assert.deepEqual(
    graph.rows[0].slots["100000"].map((task) => task.title),
    ["第一项", "第二项已编辑"],
  );
});

test("a fork in the first column has turning room and horizontal tangents at both ends", () => {
  const day = "2026-12-15";
  let r = parallelBranch(project("图"), "支线");
  r = record(r, r.branches[1].id, blank("首个任务", day));
  const { tracks, main, margin, step } = geometry(timeline(r, day), 900, 480);
  const branch = tracks.find((t) => t.index === 1);
  const [start, y, c1, y1, c2, y2, end, dest] = branch.path.match(/[\d.]+/g).map(Number);
  assert.equal(y, main);
  assert.equal(y1, main);
  assert.equal(y2, branch.y);
  assert.equal(dest, branch.y);
  assert.ok(start >= 0 && start < c1 && c2 < end && end < margin + step / 2);
  assert.ok(end - start >= 40);
});

test("board columns survive edits, reload and encrypted backup without changing task IDs", async () => {
  const line = project("列", [blank("需求")]);
  const act = client([line]);
  const renamed = act("saveColumn", { id: 0, name: " 收件箱 ", icon: "tray" });
  assert.deepEqual(renamed.repos[0].branches, line.branches);
  assert.equal(renamed.repos[0].columns[0].name, "收件箱");
  assert.equal(renamed.repos[0].columns[0].icon, "tray");
  const b = act("branch", { name: "测试" }).selection.branchId;
  const added = act("saveColumn", { name: "验收", icon: "eye" });
  const list = added.repos[0].columns.at(-1);
  const made = act("new", { name: "检查交付", day: "2026-12-31", column: list.id });
  const task = made.repos[0].branches[1].tasks[0];
  assert.equal(task.status, list.id);
  act("select", { repo: line.id, branch: "main" });
  const edited = act("saveColumn", { id: list.id, name: "复查", icon: "flag" });
  assert.deepEqual(edited.repos[0].branches[1].tasks[0], task);
  const pass = "columns-roundtrip";
  const copy = await unseal(await seal(edited.repos, pass), pass);
  const again = client(copy);
  const moved = again("move", { id: line.branches[0].tasks[0].id, status: list.id });
  assert.equal(moved.repos[0].events.at(-1).kind, "移至复查");
  assert.equal(moved.repos[0].branches[0].tasks[0].status, list.id);
  assert.equal(moved.repos[0].columns.at(-1).icon, "flag");
  assert.throws(() => again("completed", { repo: line.id, id: b, all: false }), /未完成/);
  again("saveColumn", { id: 2, name: "已交付", icon: "paperplane" });
  const done = again("completed", { repo: line.id, id: b, all: true });
  assert.equal(done.repos[0].history[0].tasks[0].status, 2);
  assert.equal(done.repos[0].events.at(-2).kind, "移至已交付");
  validate(done.repos);
});

test("a moved branch carries columns used only in its history to the destination", () => {
  const source = project("迁移");
  const act = client([source]);
  const id = act("branch", { name: "发布" }).selection.branchId;
  const columns = act("saveColumn", { name: "审核", icon: "eye" }).repos[0].columns;
  const status = columns.at(-1).id;
  const made = act("new", { column: status, name: "任务", day: "2026-12-31" });
  act("move", { id: made.repos[0].branches[1].tasks[0].id, status: 1 });
  act("saveColumn", { name: "暂缓", icon: "pause" });
  const second = act("newLine", { space: source.id, name: "二" });
  assert.equal(second.repos[1].columns, undefined);
  const moved = act("moveBranch", { repo: source.id, id, target: second.selection.repoId });
  assert.deepEqual(moved.repos[1].columns, columns);
  assert.equal(moved.repos[1].branches[1].tasks[0].status, 1);
  validate(moved.repos);
});

test("default and empty custom lists move without rewriting tasks, events or completion", async () => {
  const repo = project("排序", [blank("甲"), { ...blank("乙"), status: 2 }]);
  const act = client([repo, project("另一个故事")]);
  const order = (state) => columnsFor(state.repos[0]).map((c) => c.id);
  const first = act("moveColumn", { id: 2, target: 0 });
  assert.deepEqual(order(first), [2, 0, 1]);
  assert.deepEqual(first.repos[0].branches, repo.branches);
  assert.deepEqual(first.repos[0].events, repo.events);
  assert.deepEqual(order(act("moveColumn", { id: 2, target: 1 })), [0, 1, 2]);
  const added = act("saveColumn", { name: "复核", icon: "eye" });
  const extra = added.repos[0].columns.at(-1).id;
  assert.deepEqual(order(added), [0, 1, 2, extra]);
  const branch = act("branch", { name: "迭代" });
  const moved = act("moveColumn", { id: extra, target: 1 });
  assert.deepEqual(order(moved), [0, extra, 1, 2]);
  assert.deepEqual(moved.selection, branch.selection);
  assert.deepEqual(moved.repos[0].branches, branch.repos[0].branches);
  assert.deepEqual(moved.repos[1], branch.repos[1]);
  const renamed = act("saveColumn", { id: extra, name: "验收", icon: "flag" });
  assert.equal(columnsFor(renamed.repos[0])[1].name, "验收");
  act("new", { name: "交付", day: "2027-01-02", column: extra });
  const result = act("select", { repo: repo.id });
  const pass = "test-column-order";
  const restored = await unseal(await seal(result.repos, pass), pass);
  assert.deepEqual(order(client(restored)("load")), [0, extra, 1, 2]);
  assert.equal(restored[0].branches[1].tasks[0].status, extra);
  assert.equal(restored[0].branches[0].tasks[1].status, 2);
});

test("no-op drop, invalid targets and malformed board order never modify cards", () => {
  const act = client([project("排序", [blank("保留")])]);
  const before = act("load");
  assert.deepEqual(act("moveColumn", { id: 1, target: 1 }), before);
  for (const fields of [{ id: 8, target: 0 }, { id: 1, target: "0" }, { id: 1 }]) {
    assert.throws(() => act("moveColumn", fields), /列表/);
    assert.deepEqual(act("load"), before);
  }
  for (const columnOrder of [[0, 1], [1, 0, 1, 2], [0, 1, 2, 6], "012"]) {
    assert.throws(() => validate([{ ...before.repos[0], columnOrder, columnOrderChangedAt: 100 }]));
  }
});

test("invalid list definitions and unknown drag targets cannot orphan a card", () => {
  const task = blank("保留");
  const act = client([project("测试", [task])]);
  assert.throws(() => act("saveColumn", { name: "  ", icon: "flag" }), /名称/);
  assert.throws(() => act("saveColumn", { name: "待处理", icon: "flag" }), /已存在/);
  assert.throws(() => act("saveColumn", { id: 1, name: "处理中", icon: "bad" }), /图标/);
  assert.throws(() => act("move", { id: task.id, status: 5 }), /看板列/);
  const saved = act("saveColumn", { name: "验收", icon: "eye" });
  saved.repos[0].columns[3].id = 0;
  assert.throws(() => validate(saved.repos), /看板列/);
});

test("only verified collaborators can be added, historical assignments can be removed", () => {
  const act = client([project("多人指派")]);
  const a = { id: 12, login: "one" }, b = { id: 23, login: "two" };
  const outsider = { id: 34, login: "elsewhere" };
  const fields = { name: "交付", day: "2026-12-18", collaborators: [a, b] };
  const before = act("load");
  assert.throws(() => act("new", { name: "交付", day: fields.day, assignees: [a] }), /负责人/);
  for (const assignees of [[a, a], [a, outsider], [a, { ...b, login: "wrong" }],
    [a, { ...b, url: "other" }], [null], "one"]) {
    assert.throws(() => act("new", { ...fields, assignees }), /负责人/);
    assert.deepEqual(act("load"), before);
  }
  const assigned = act("new", { ...fields, assignees: [a, b] }).repos;
  const task = assigned[0].branches[0].tasks[0];
  assert.deepEqual(task.assignee, a);
  assert.deepEqual(task.additionalAssignees, [b]);
  const edit = { id: task.id, name: "原有任务", day: task.day, due: 1439, notes: "",
    priority: 1, collaborators: [a] };
  const kept = act("edit", { ...edit, assignees: [a, b] }).repos;
  assert.deepEqual(kept[0].branches[0].tasks[0].additionalAssignees, [b]);
  const cleared = act("edit", { ...edit, assignees: [] }).repos;
  assert.deepEqual(cleared[0].branches[0].tasks[0], {
    id: task.id, createdAt: task.createdAt, title: "原有任务", day: task.day,
    due: 1439, notes: "", priority: 1, status: 0, rank: task.rank,
  });
  assert.throws(() => act("edit", { ...edit, assignees: [b] }), /负责人/);
  const invalid = structuredClone(assigned);
  invalid[0].branches[0].tasks[0].additionalAssignees = [a];
  assert.throws(() => validate(invalid));
});

test("completed branches stay in their original lanes with frozen tasks, outside the active scope", async () => {
  const main = { ...blank("主线"), createdAt: 1000 };
  let line = parallelBranch(project("分支归档", [main]), "已交付");
  const id = line.branches[1].id;
  const first = { ...blank("首项"), createdAt: 2000 };
  const last = { ...blank("末项"), createdAt: 3000 };
  line = record(record(line, id, first), id, last);
  line = record(line, id, first, true);
  line = parallelBranch(line, "仍在进行");
  const sibling = line.branches[2].id;
  line = record(line, sibling, { ...blank("在办"), createdAt: 4000 });
  const overview = (r) => JSON.parse(run(JSON.stringify({ repos: [r] }), '{"action":"lineDetail"}'));
  const positions = (r) => overview(r).timeline.rows.map(({ id, index, colorSlot }) => [id, index, colorSlot]);
  const before = positions(line);
  const done = closeBranch(line, id, "completed", true);
  const [restored] = await unseal(await seal([done], "branch-return-test"), "branch-return-test");
  assert.deepEqual(positions(restored), before);
  const graph = overview(restored);
  const row = graph.timeline.rows.find((r) => r.id === id);
  assert.equal(row.completed, true);
  assert.equal(row.merged, false);
  assert.equal(row.forkKey, "2000");
  assert.deepEqual(Object.keys(row.slots), ["3000"]);
  assert.deepEqual(row.slots["3000"], restored.history[0].tasks);
  assert.equal(row.slots["3000"][0].status, 2);
  assert.ok(graph.events.some((e) => e.kind === "completed" && e.branch === id));
  assert.deepEqual(restored.branches[0].tasks, [main]);
  assert.equal(taskScope(restored, restored.branches[0]).owners.has(last.id), false);
  const solo = JSON.parse(run(JSON.stringify({
    repos: [restored], selection: { repoId: line.id, branchId: sibling },
  }), '{"action":"branchDetail"}'));
  assert.deepEqual(solo.timeline.rows.map((r) => r.id), [sibling]);
  assert.equal(solo.timeline.rows[0].index, 0);
  const deleted = closeBranch(restored, sibling, "deleted", false);
  assert.deepEqual(overview(deleted).timeline.rows.map((r) => r.id), [id, "main"]);
});

test("completed legacy branches omit inherited tasks and keep empty branches in the graph", () => {
  const parent = { ...blank("已从主线删除"), createdAt: 1000 };
  let line = withBranch(project("旧版", [parent]), "历史支线");
  const id = line.branches[1].id;
  const own = { ...blank("支线独立任务"), createdAt: 2000 };
  line = record(line, id, own);
  line = closeBranch(line, id, "completed", true);
  line = record(line, "main", parent, true);
  line = parallelBranch(line, "空支线");
  const empty = line.branches[1].id;
  line = closeBranch(line, empty, "completed", true);
  const raw = structuredClone(line);
  const detail = JSON.parse(run(JSON.stringify({ repos: [line] }), '{"action":"lineDetail"}'));
  const row = detail.timeline.rows.find((r) => r.id === id);
  assert.equal(row.forkKey, "2000");
  assert.deepEqual(Object.values(row.slots).flat().map((t) => t.id), [own.id]);
  const blankRow = detail.timeline.rows.find((r) => r.id === empty);
  assert.equal(blankRow.completed, true);
  assert.equal(blankRow.forkKey, null);
  assert.deepEqual(blankRow.slots, {});
  assert.deepEqual(lineView(line).timeline.history.find((r) => r.id === id).tasks.map((t) => t.id), [own.id]);
  assert.deepEqual(line, raw);
});

test("completing a moved legacy fork does not resurrect copies from its former main line", () => {
  const original = { ...blank("来自原主线"), createdAt: 1000 };
  let source = withBranch(project("旧版迁移", [original]), "迁移支线");
  const id = source.branches[1].id;
  const own = { ...blank("迁移任务"), createdAt: 2000 };
  source = record(source, id, own);
  const target = { ...project(source.name), spaceId: source.id, lineName: "新主线" };
  const act = client([source, target]);
  act("moveBranch", { repo: source.id, id, target: target.id });
  act("select", { repo: target.id });
  const done = act("completed", { repo: target.id, id, all: true });
  const graph = JSON.parse(run(JSON.stringify(done), '{"action":"lineDetail"}'));
  const row = graph.timeline.rows.find((r) => r.id === id);
  assert.deepEqual(Object.values(row.slots).flat().map((t) => t.title), [own.title]);
  assert.equal(row.forkKey, "2000");
  assert.ok(!graph.events.some((e) => e.task?.id === original.id));
});
