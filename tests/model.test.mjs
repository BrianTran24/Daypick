import { test } from "node:test";
import assert from "node:assert/strict";
import {
  project,
  record,
  moveCard,
  ordered,
  withBranch,
  blank,
  fork,
  integrate,
  compare,
  lanes,
  monday,
  add,
} from "../src/model.js";
import { parseEntry, priorities, priorityOrder } from "../src/entry.js";
import { layout } from "../src/graphLayout.js";
function fixture() {
  const initial = blank("原任务");
  const repo = project("工作室", [initial]);
  const branch = fork(repo, "试验");
  repo.branches.push(branch);
  return { initial, repo, branch, main: repo.branches[0] };
}
test("Branch schedule stays isolated, merge includes independent new tasks on both sides", () => {
  const { initial, repo, branch, main } = fixture();
  const scheduled = { ...initial, day: "2026-12-14", start: 840 };
  const mainOnly = blank("主线新增"),
    other = blank("分支新增");
  branch.tasks = [scheduled, other];
  main.tasks = [initial, mainOnly];
  assert.equal(main.tasks[0].day, "");
  assert.equal(compare(main.tasks, branch).length, 2);
  const after = integrate(repo, branch, {});
  assert.deepEqual(after.branches[0].tasks, [scheduled, mainOnly, other]);
  assert.equal(after.branches.length, 1);
  assert.equal(after.history[0].count, 2);
});
test("Different edits require explicit resolution, including deletion versus edit", () => {
  const { initial, repo, branch, main } = fixture();
  main.tasks = [{ ...initial, title: "主线编辑" }];
  for (const next of [[{ ...initial, status: 2 }], []]) {
    branch.tasks = next;
    assert.throws(() => integrate(repo, branch, {}), /冲突/);
    assert.deepEqual(
      integrate(repo, branch, { [initial.id]: "main" }).branches[0].tasks,
      main.tasks,
    );
    assert.deepEqual(
      integrate(repo, branch, { [initial.id]: "branch" }).branches[0].tasks,
      next,
    );
  }
});
test("A second branch sees conflicts after the first merges, identical edits are skipped", () => {
  const { initial, repo, branch } = fixture();
  const sibling = fork(repo, "平行尝试");
  repo.branches.push(sibling);
  branch.tasks = [{ ...initial, status: 2 }];
  sibling.tasks = [{ ...initial, title: "修改" }];
  const next = integrate(repo, branch, {});
  assert.equal(next.branches[1].id, sibling.id);
  assert.equal(compare(next.branches[0].tasks, sibling)[0].conflict, true);
  assert.deepEqual(compare(branch.tasks, branch), []);
});
test("Calendar assigns overlapping tasks separate columns and handles year boundaries", () => {
  const tasks = [
    { start: 600, len: 60 },
    { start: 630, len: 30 },
    { start: 660, len: 60 },
  ];
  assert.deepEqual(
    lanes(tasks).map((t) => [t.lane, t.total]),
    [
      [0, 2],
      [1, 2],
      [0, 1],
    ],
  );
  assert.equal(monday("2027-01-01"), "2026-12-28");
  assert.equal(add("2026-12-31", 1), "2027-01-01");
});

test("Parse trailing deadline, priority and notes while preserving title text", () => {
  const today = "2026-12-31";
  assert.deepEqual(
    parseEntry("评审首页 明天 15:00 P1 // 带上两版方案", today),
    {
      title: "评审首页",
      day: "2027-01-01",
      due: 900,
      priority: 0,
      notes: "带上两版方案",
    },
  );
  assert.deepEqual(parseEntry("讨论 P1 方案 p3 2028-02-29 0：00", today), {
    title: "讨论 P1 方案",
    day: "2028-02-29",
    due: 0,
    priority: 2,
    notes: "",
  });
  assert.match(parseEntry("申请 2027-02-29", today).error, /日期/);
  assert.match(parseEntry("跑步 24:01", today).error, /时间/);
  assert.equal(parseEntry("明天", today).title, "明天");
});

test("Chinese priority shortcuts preserve stored levels, titles and notes", () => {
  const today = "2026-12-31";
  assert.deepEqual(priorityOrder.map((i) => priorities[i]), ["低", "中", "高"]);
  for (const [name, level] of [["低", 2], ["中", 1], ["高", 0]]) {
    assert.deepEqual(parseEntry("确认 高 分辨率 明天 15:00 " + name + " // 保留 中", today), {
      title: "确认 高 分辨率", day: "2027-01-01", due: 900, priority: level, notes: "保留 中",
    });
    assert.equal(parseEntry("交付 " + name + " 今天", today).priority, level);
    assert.equal(parseEntry(name, today).title, name);
  }
  assert.equal(parseEntry("评审中 明天", today).title, "评审中");
  assert.equal(parseEntry("评审中 明天", today).priority, undefined);
});

test("New tasks enter pending at the top, regardless of deadline and supplied status", () => {
  const r = record(project("测试", [blank("旧任务")]), "main", {
    ...blank("新任务", "2026-12-15", 900),
    status: 2,
  });
  const pending = ordered(r.branches[0].tasks, 0);
  assert.deepEqual(
    pending.map((t) => t.title),
    ["新任务", "旧任务"],
  );
  assert.equal(pending[0].priority, 1);
  assert.equal(pending[1].day, "");
  assert.equal("start" in pending[0], false);
  assert.equal("len" in pending[0], false);
});

test("Move from pending to empty columns, reopen and reorder with no duplicate events", () => {
  const a = blank("A"),
    b = blank("B");
  let r = record(record(project("测试"), "main", a), "main", b);
  for (const status of [1, 2, 0]) {
    r = moveCard(
      r,
      "main",
      r.branches[0].tasks.find((t) => t.id === b.id),
      status,
    );
    assert.equal(r.events.at(-1).task.status, status);
    assert.equal(r.branches[0].tasks.length, 2);
  }
  assert.deepEqual(
    ordered(r.branches[0].tasks, 0).map((t) => t.title),
    ["A", "B"],
  );
  r = moveCard(r, "main", r.branches[0].tasks[0], 0, a.id);
  assert.deepEqual(
    ordered(r.branches[0].tasks, 0).map((t) => t.title),
    ["B", "A"],
  );
  assert.equal(moveCard(r, "main", r.branches[0].tasks[0], 0, a.id), r);
  assert.equal(r.events[2].task.status, 0);
  assert.equal(r.events[3].task.status, 1);
});

test("Insert a card between simultaneous main and branch additions after merging", () => {
  const other = blank("待移动");
  let r = withBranch(project("测试", [other]), "试验");
  const branch = r.branches[1].id;
  const b = blank("分支新增");
  r = record(r, branch, b);
  r = record(r, "main", blank("主线新增"));
  r = integrate(r, r.branches[1], {});
  r = moveCard(r, "main", other, 0, b.id);
  assert.deepEqual(
    ordered(r.branches[0].tasks, 0).map((t) => t.title),
    ["主线新增", "待移动", "分支新增"],
  );
});

test("Graph uses the fork as parent for both lanes and connects both tips at merge", () => {
  let r = withBranch(project("测试"), "设计");
  const id = r.branches[1].id;
  r = record(r, id, blank("分支任务"));
  r = record(r, "main", blank("主线任务"));
  r = integrate(r, r.branches[1], {});
  const { nodes, edges } = layout(JSON.parse(JSON.stringify(r)));
  const [merge, main, feature, fork, root] = nodes;
  assert.equal(merge.entry.kind, "merge");
  assert.equal(merge.ref.name, "设计");
  assert.ok(merge.y < main.y && main.y < feature.y);
  assert.equal(merge.x, root.x);
  assert.ok(feature.x > root.x);
  assert.deepEqual(
    edges.map((e) => [e.from.entry.id, e.to.entry.id]),
    [
      [root, fork],
      [fork, feature],
      [fork, main],
      [main, merge],
      [feature, merge],
    ].map((pair) => pair.map((n) => n.entry.id)),
  );
});

import { timeline, geometry } from "../src/timeline.js";
test("Deadline columns sort by day and time, keeping undated and distant cards accessible", () => {
  const repo = project("图", [
    blank("无日期"),
    blank("明早", "2027-01-01", 540),
    blank("今天", "2026-12-31", 840),
    blank("凌晨", "2027-01-01", 0),
    blank("远期", "2028-05-01"),
  ]);
  const { dates, rows } = timeline(repo, "2026-12-31");
  assert.equal(dates.at(-1), "");
  assert.deepEqual(dates.slice(0, 3), [
    "2026-12-31",
    "2027-01-01",
    "2028-05-01",
  ]);
  assert.ok(dates.length <= 5);
  assert.deepEqual(
    rows[0].slots.get("2027-01-01").map((e) => e.title),
    ["凌晨", "明早"],
  );
  assert.equal(rows[0].slots.get("")[0].title, "无日期");
});
test("Branch lanes show latest changes and exclude inherited and removed cards", () => {
  const initial = blank("主线任务");
  let r = withBranch(project("图", [initial]), "一");
  const b = r.branches[1].id;
  assert.equal(timeline(r, "2026-12-14").rows[0].slots.size, 0);
  r = moveCard(r, b, initial, 1);
  r = moveCard(r, b, r.branches[1].tasks[0], 2);
  const tasks = timeline(r, "2026-12-14").rows.map((row) =>
    row.slots.get("").map((e) => e.task.status),
  );
  assert.deepEqual(tasks, [[2], [0]]);
  r = record(r, b, r.branches[1].tasks[0], true);
  assert.equal(timeline(r, "2026-12-14").rows[0].slots.size, 0);
});
test("Two branches surround the spine, with a closed path for a merged branch", () => {
  let r = withBranch(withBranch(project("项目"), "上方"), "下方");
  const task = blank("结果", "2026-12-16", 1000);
  r = record(r, r.branches[2].id, task);
  r = integrate(r, r.branches[2], {});
  const d = timeline(JSON.parse(JSON.stringify(r)), "2026-12-14");
  const { main, tracks, body } = geometry(d, 900, 480);
  const [upper, middle, lower] = tracks;
  assert.equal(middle.y, main);
  assert.ok(upper.y + upper.size / 2 < main - middle.size / 2);
  assert.ok(lower.y - lower.size / 2 > main + middle.size / 2);
  assert.ok(lower.y + lower.size / 2 <= body);
  assert.ok(upper.path.endsWith("H" + upper.to));
  assert.ok(lower.path.endsWith(lower.to + " " + main));
  assert.equal(lower.merged, true);
  assert.equal(middle.slots.get(task.day)[0].task.id, task.id);
  assert.equal(lower.slots.get(task.day)[0].task.id, task.id);
});

import { closeBranch, scopeName, eventTitle } from "../src/model.js";
import { heatmap } from "../src/heatmapData.js";
import { seal, unseal, validate } from "../src/vault.js";

test("Closing a branch requires consent and cannot edit other branches or original tasks", async () => {
  const original = [
    blank("任务A"),
    { ...blank("任务B"), status: 1 },
    { ...blank("任务C"), status: 2 },
  ];
  const r = withBranch(withBranch(project("空间", original), "一"), "二");
  const id = r.branches[1].id;
  const before = structuredClone(r);
  for (const state of ["completed", "deleted"]) {
    assert.throws(() => closeBranch(r, "main", state, true));
    assert.throws(() => closeBranch(r, id, state), /确认/);
  }
  assert.throws(() => closeBranch(r, id, "completed", false));
  const done = closeBranch(r, id, "completed", true);
  assert.deepEqual(done.branches, [before.branches[0], before.branches[2]]);
  assert.deepEqual(
    done.history[0].tasks.map((t) => t.status),
    [2, 2, 2],
  );
  assert.equal(done.events.filter((e) => e.kind === "移至已完成").length, 2);
  assert.equal(
    timeline(done, "2026-12-14").rows.find((b) => b.ref.id === id).merged,
    false,
  );
  assert.deepEqual(r, before);
  const password = "local-test-example";
  assert.deepEqual(await unseal(await seal([done], password), password), [
    done,
  ]);
  assert.throws(() =>
    validate([{ ...done, events: done.events.slice(0, -1) }]),
  );
});
test("Deleting a branch with and without finishing its tasks preserves the chosen history", () => {
  const r = withBranch(project("空间", [blank("待处理")]), "测试");
  const id = r.branches[1].id;
  for (const all of [false, true]) {
    const after = closeBranch(r, id, "deleted", all);
    assert.deepEqual(after.branches, [r.branches[0]]);
    assert.equal(after.events.at(-1).kind, "deleted");
    assert.equal(
      after.events.filter((e) => e.kind === "移至已完成").length,
      Number(all),
    );
    assert.equal(timeline(after, "2026-12-14").rows.length, 1);
    assert.equal(layout(after).nodes[0].ref.id, id);
    validate([after]);
  }
  const empty = withBranch(project("空间"), "新分支");
  assert.equal(
    closeBranch(empty, empty.branches[1].id, "completed").history[0].count,
    0,
  );
});
test("Legacy labels are presented without renaming user content", () => {
  assert.equal(scopeName({ id: "main", name: "主线" }), "任务");
  assert.equal(scopeName({ id: "other", name: "主线" }), "主线");
  assert.equal(
    eventTitle({ kind: "root", title: "创建事务「事务」" }),
    "创建空间「事务」",
  );
  assert.equal(eventTitle({ kind: "新增", title: "从主线创建" }), "从主线创建");
});
test("Heatmap counts by local deadline and priority with leap day, undated tasks and a 54-week year", () => {
  const tasks = [
    blank("a", "2024-02-29"),
    { ...blank("b", "2024-02-29"), priority: 0, status: 2 },
    blank("c", "2025-01-01"),
    blank("d"),
  ];
  const data = heatmap(tasks, 2024);
  assert.equal(data.count, 2);
  assert.equal(data.cells.length, 366);
  assert.deepEqual(data.cells[59], { day: "2024-02-29", count: 2 });
  assert.equal(data.groups.get("").length, 1);
  assert.equal(heatmap(tasks, 2024, 0).count, 1);
  assert.equal(heatmap(tasks, 2025).count, 1);
  assert.equal(heatmap([], 2012).weeks, 54);
  assert.equal(heatmap([], 2012).cells.at(-1).day, "2012-12-31");
});
