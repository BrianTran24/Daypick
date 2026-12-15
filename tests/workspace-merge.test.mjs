import { test } from "node:test";
import assert from "node:assert/strict";
import { run } from "../macos/Domain.js";
import { columnsFor } from "../src/columns.js";
import { project, blank, parallelBranch } from "../src/model.js";
import { seal, unseal } from "../src/vault.js";

function setup(t) {
  const clock = t.mock.method(Date, "now", () => 1000);
  const one = blank("甲"),
    two = blank("乙");
  const base = [project("示例", [one, two])];
  function act(repos, at, action, fields) {
    clock.mock.mockImplementation(() => at);
    const state = JSON.stringify({ repos });
    return JSON.parse(run(state, JSON.stringify({ action, today: "2026-12-15", ...fields })));
  }
  function write(repos, at, action, fields) {
    return act(repos, at, action, fields).repos;
  }
  function merge(local, remote, from = base) {
    const result = act(local, 9999, "reconcile", {
      base: JSON.stringify(from),
      remote: JSON.stringify(remote),
    });
    return { ...result, repos: JSON.parse(result.content) };
  }
  const move = (status, id = one.id) => ({ id, status });
  const schedule = (day, due) => ({ id: one.id, day, due });
  const edit = (name, notes = "") => ({ id: one.id, name, notes, day: "", due: 1439, priority: 1 });
  return { one, two, base, write, merge, move, schedule, edit };
}
const main = (rows) => rows[0].branches[0].tasks;

test("assignment merges independently and encrypted history preserves both editors", async (t) => {
  const { base, write, merge, edit } = setup(t);
  const writer = { github: { id: 71, login: "first-writer" } };
  const collaborator = { id: 72, login: "designer" };
  const author = { github: collaborator };
  const assigned = write(base, 2000, "edit", { ...edit("甲"), assignee: collaborator, author: writer });
  const named = write(base, 3000, "edit", { ...edit("新标题"), author });
  const both = merge(assigned, named).repos;
  assert.equal(main(both)[0].title, "新标题");
  assert.deepEqual(main(both)[0].assignee, collaborator);
  for (const snapshot of [assigned, named]) {
    const event = snapshot[0].events.at(-1);
    assert.deepEqual(both[0].events.find((e) => e.id === event.id), event);
  }
  const changed = write(both, 4000, "edit", { ...edit("新标题"), assignee: writer.github, author });
  const cleared = write(both, 5000, "edit", { ...edit("新标题"), assignee: null, author: writer });
  for (const [a, b] of [[changed, cleared], [cleared, changed]]) {
    assert.equal(main(merge(a, b, both).repos)[0].assignee, undefined);
  }
  const password = "daypick-people-fixture";
  const bytes = await seal(both, password);
  assert.equal(Buffer.from(bytes).includes(Buffer.from(writer.github.login)), false);
  assert.equal(Buffer.from(bytes).includes(Buffer.from(collaborator.login)), false);
  assert.deepEqual(await unseal(bytes, password), both);
});

test("the last edit of each changed field wins, not submission or creation order", async (t) => {
  const { base, one, two, write, merge, edit, move } = setup(t);
  const a = write(base, 2000, "edit", edit("旧标题", "甲的备注"));
  const b = write(base, 3000, "edit", edit("新标题"));
  const c = write(a, 4000, "edit", edit("旧标题", "后改的备注"));
  const d = write(b, 5000, "move", move(2, two.id));
  for (const [left, right] of [
    [c, d],
    [d, c],
  ]) {
    const result = merge(left, right);
    const [first, second] = main(result.repos);
    assert.equal(first.title, "新标题");
    assert.equal(first.notes, "后改的备注");
    assert.equal(first.createdAt, one.createdAt);
    assert.equal(second.status, 2);
    assert.equal(result.localWins + result.remoteWins, 1);
    const expected = new Set([...left[0].events, ...right[0].events].map((e) => e.id));
    assert.equal(result.repos[0].events.length, expected.size);
    assert.deepEqual(new Set(result.repos[0].events.map((e) => e.id)), expected);
  }
  const merged = merge(c, d).repos;
  const pass = "test-only-time-merge";
  const bytes = await seal(merged, pass);
  assert.equal(Buffer.from(bytes).includes(Buffer.from("新标题")), false);
  assert.deepEqual(await unseal(bytes, pass), merged);
  assert.deepEqual(merge(merged, merged).repos, merged);
});

test("deadlines and board positions are atomic, including field reverts and equal times", (t) => {
  const { base, write, merge, schedule, move } = setup(t);
  const a = write(base, 2000, "schedule", schedule("2027-01-04", 600));
  const b = write(base, 3000, "schedule", schedule("2027-02-05", 1439));
  const c = write(a, 4000, "move", move(1));
  const d = write(b, 3000, "move", move(2));
  const m = merge(c, d);
  assert.deepEqual(main(m.repos)[0], { ...main(b)[0], status: 1, rank: main(c)[0].rank });
  assert.equal(m.localWins, 1);
  assert.equal(m.remoteWins, 1);
  const tie = merge(write(base, 3000, "move", move(1)), d);
  assert.equal(tie.ties, 1);
  assert.equal(main(tie.repos)[0].status, 2);
  const restored = write(a, 5000, "schedule", schedule("", 1439));
  assert.equal(main(merge(restored, b).repos)[0].day, "");
});

test("delete competes with the last edit and does not remove unrelated changes", (t) => {
  const { base, one, two, write, merge, move, edit } = setup(t);
  const deletion = write(base, 3000, "remove", { id: one.id });
  const early = write(base, 2000, "edit", edit("旧任务"));
  const later = write(early, 4000, "edit", edit("重新编辑"));
  const unrelated = write(early, 5000, "move", move(2, two.id));
  for (const [left, right] of [
    [deletion, unrelated],
    [unrelated, deletion],
  ]) {
    const rows = main(merge(left, right).repos);
    assert.equal(rows.length, 1);
    assert.equal(rows[0].id, two.id);
    assert.equal(rows[0].status, 2);
  }
  for (const [left, right] of [
    [deletion, later],
    [later, deletion],
  ]) {
    assert.equal(main(merge(left, right).repos)[0].title, "重新编辑");
  }
});

test("independent additions, new branches, renames and different stories retain their history", (t) => {
  const { base, write, merge } = setup(t);
  const add = (name) => ({ name, day: "2026-12-15", due: 1439, priority: 1 });
  const a = write(base, 2200, "new", add("A"));
  const b = write(base, 2300, "new", add("B"));
  const combined = merge(a, b).repos;
  assert.deepEqual(
    main(combined)
      .map((x) => x.title)
      .sort(),
    ["A", "B", "乙", "甲"],
  );
  const branch = parallelBranch(a[0], "支线");
  const renamed = (s, at, name) => write(s, at, "renameSpace", { space: base[0].id, name });
  const result = merge(renamed([branch], 4000, "新名字"), renamed(b, 3000, "旧名字"));
  assert.equal(result.repos[0].name, "新名字");
  assert.equal(result.repos[0].branches[1].name, "支线");
  assert.equal(main(result.repos).length, 4);
  const other = project("另一个故事");
  assert.deepEqual(merge([...a, other], b).repos[1], other);
});

test("legacy edits without clocks can merge when disjoint but cannot invent a winner", (t) => {
  const { base, write, merge, move, edit } = setup(t);
  const legacy = structuredClone(base);
  main(legacy)[0].title = "旧客户端";
  const current = write(base, 3000, "edit", edit("新客户端"));
  assert.throws(() => merge(current, legacy), /缺少时间/);
  const other = write(base, 3000, "move", move(1));
  assert.equal(main(merge(other, legacy).repos)[0].title, "旧客户端");
  assert.equal(main(merge(other, legacy).repos)[0].status, 1);
});

test("a concurrent rename applies to new lines and is counted once per story", (t) => {
  const { base, write, merge } = setup(t);
  const space = base[0].id;
  const initial = write(base, 1100, "newLine", { space, name: "第二条线" });
  const local = write(initial, 2000, "renameSpace", { space, name: "甲改名" });
  const added = write(local, 4000, "newLine", { space, name: "第三条线" });
  const remote = write(initial, 3000, "renameSpace", { space, name: "乙改名" });
  for (const [left, right] of [
    [added, remote],
    [remote, added],
  ]) {
    const result = merge(left, right, initial);
    assert.equal(result.localWins + result.remoteWins, 1);
    assert.deepEqual(
      result.repos.map((r) => r.name),
      ["乙改名", "乙改名", "乙改名"],
    );
    assert.ok(result.repos.every((r) => r.nameChangedAt === 3000));
  }
});

test("a stale time from a legacy client is never treated as a new edit", (t) => {
  const { base, write, merge } = setup(t);
  const space = base[0].id;
  const initial = write(base, 1200, "renameSpace", { space, name: "初次改名" });
  const local = write(initial, 2000, "renameSpace", { space, name: "甲修改" });
  const legacy = structuredClone(initial);
  legacy[0].name = "旧版修改";
  assert.throws(() => merge(local, legacy, initial), /缺少时间/);
});

test("clearing tags competes only with tags, leaving a later priority edit intact", (t) => {
  const { base, write, merge, edit } = setup(t);
  const tagged = (name) => ({ ...edit("甲"), tags: name ? [{ name, color: "blue" }] : [] });
  const initial = write(base, 1200, "edit", tagged("原标签"));
  const a = write(initial, 3000, "edit", tagged(""));
  const b = write(initial, 2000, "edit", tagged("新标签"));
  const other = write(b, 4000, "edit", { ...tagged("新标签"), priority: 2 });
  for (const [left, right] of [
    [a, other],
    [other, a],
  ]) {
    const task = main(merge(left, right, initial).repos)[0];
    assert.equal(task.tags, undefined);
    assert.equal(task.priority, 2);
  }
});

test("closing a branch while another device edits it keeps both versions untouched", (t) => {
  const { base, write, merge } = setup(t);
  const [line] = write(base, 1200, "branch", { name: "支线" });
  const id = line.branches[1].id;
  const closed = write([line], 2000, "completed", { id, all: true });
  const edited = write([line], 3000, "new", {
    name: "支线新任务",
    day: "2026-12-15",
    due: 1439,
    priority: 1,
    destination: { repoId: line.id, branchId: id },
  });
  const original = structuredClone([closed, edited]);
  assert.throws(() => merge(closed, edited, [line]), /不兼容/);
  assert.throws(() => merge(edited, closed, [line]), /不兼容/);
  assert.deepEqual([closed, edited], original);
});

test("board order survives concurrent card changes, list edits, additions and competing moves", (t) => {
  const { base, write, merge, move } = setup(t);
  const source = write(base, 1100, "moveColumn", { id: 2, target: 0 });
  const earlier = write(source, 1200, "moveColumn", { id: 0, target: 1 });
  const later = write(source, 1300, "moveColumn", { id: 2, target: 1 });
  const rename = write(earlier, 1400, "saveColumn", { id: 1, name: "制作", icon: "hammer" });
  const add = write(rename, 1500, "saveColumn", { name: "验收", icon: "eye" });
  const edit = write(add, 1600, "move", move(2));
  for (const [local, remote] of [[edit, later], [later, edit]]) {
    const result = merge(local, remote, source);
    const lists = columnsFor(result.repos[0]);
    assert.deepEqual(lists.map((c) => c.name), ["待处理", "制作", "已完成", "验收"]);
    assert.equal(lists[1].icon, "hammer");
    assert.equal(main(result.repos)[0].status, 2);
    assert.equal(result.localWins + result.remoteWins, 1);
    assert.equal(result.repos[0].columnOrderChangedAt, 1300);
  }
  const independent = merge(source, write(base, 1900, "move", move(1)));
  assert.deepEqual(columnsFor(independent.repos[0]).map((c) => c.id), [2, 0, 1]);
  assert.equal(main(independent.repos)[0].status, 1);
});

test("two offline boards keep independent column identities, icons, names and assignments", (t) => {
  const { base, write, merge, one, two } = setup(t);
  let a = write(base, 1010, "saveColumn", { id: 0, name: "收件箱", icon: "clock" });
  let b = write(base, 1020, "saveColumn", { id: 0, name: "待处理", icon: "tray" });
  a = write(a, 1030, "saveColumn", { name: "排期", icon: "calendar" });
  b = write(b, 1040, "saveColumn", { name: "审核", icon: "eye" });
  const left = a[0].columns.at(-1).id, right = b[0].columns.at(-1).id;
  a = write(a, 1050, "move", { id: one.id, status: left });
  b = write(b, 1060, "move", { id: two.id, status: right });
  const { repos } = merge(a, b);
  const { columns } = repos[0];
  assert.equal(columns.length, 5);
  assert.equal(columns[0].name, "收件箱");
  assert.equal(columns[0].icon, "tray");
  const names = main(repos).map((task) => columns.find((c) => c.id === task.status).name);
  assert.deepEqual(names, ["排期", "审核"]);
});

test("multiple assignees form one field and survive concurrent unrelated edits", async (t) => {
  const { base, write, merge, edit, move } = setup(t);
  const alex = { id: 17, login: "alex" };
  const lee = { id: 28, login: "lee" };
  const sam = { id: 39, login: "sam" };
  const collaborators = [alex, lee, sam];
  const assign = (from, at, assignees) =>
    write(from, at, "edit", { ...edit("甲"), assignees, collaborators });
  const pair = assign(base, 2000, [alex, lee]);
  const moved = write(base, 3000, "move", move(2));
  const initial = merge(pair, moved).repos;
  assert.deepEqual(main(initial)[0].assignee, alex);
  assert.deepEqual(main(initial)[0].additionalAssignees, [lee]);
  assert.equal(main(initial)[0].status, 2);
  assert.deepEqual(initial[0].events.find(e => e.id === pair[0].events.at(-1).id).task,
    main(pair)[0]);
  const revised = assign(initial, 4000, [alex, sam]);
  const solo = assign(initial, 5000, [lee]);
  const empty = assign(initial, 6000, []);
  for (const [a, b] of [[revised, solo], [solo, revised]]) {
    const task = main(merge(a, b, initial).repos)[0];
    assert.deepEqual(task.assignee, lee);
    assert.equal(task.additionalAssignees, undefined);
  }
  const cleared = main(merge(empty, revised, initial).repos)[0];
  assert.equal(cleared.assignee, undefined);
  assert.equal(cleared.additionalAssignees, undefined);
  const pass = "multi-member-encrypted-test";
  const bytes = await seal(initial, pass);
  assert.deepEqual(await unseal(bytes, pass), initial);
  assert.equal(JSON.stringify(initial).includes("collaborators"), false);
});
