// Each repository owns one main line, its parallel lines and an independent log.
// Older workspaces contain one repository per space, with no grouping metadata.
import { includeColumns } from "../src/columns.js";
import { branchTasks } from "../src/branchView.js";
import { branchSlots, pinBranchSlots } from "../src/branchColors.js";
import { project } from "../src/model.js";

const spaceID = (r) => r.spaceId ?? r.id;
const lineName = (r) => r.lineName ?? "默认主线";
function members(w, id) {
  const rows = w.repos.filter((r) => spaceID(r) === id);
  if (!rows.length) throw Error("故事已变更，请重新选择");
  return rows;
}

export function manageSpace(w, p) {
  const rows = members(w, p.space);
  const name = p.name?.trim();
  if (p.action === "deleteSpace") {
    w.repos = w.repos.filter((r) => spaceID(r) !== p.space);
    if (!w.repos.length) w.repos.push(project("我的故事"));
    if (rows.some((r) => r.id === w.selection.repoId))
      w.selection = { repoId: w.repos[0].id, branchId: "main" };
    return;
  }
  if (!name) throw Error("名称不能为空");
  if (p.action === "renameSpace") {
    if (w.repos.some((r) => spaceID(r) !== p.space && r.name === name))
      throw Error("故事名称已存在");
    const now = Date.now();
    for (const r of rows) {
      if (r.name !== name) r.nameChangedAt = now;
      r.name = name;
    }
    return;
  }
  if (rows.some((r) => lineName(r) === name && r.id !== p.repo))
    throw Error("主线名称已存在");
  if (p.action === "renameLine") {
    const line = rows.find((r) => r.id === p.repo);
    if (!line) throw Error("请选择当前故事的主线");
    if (lineName(line) !== name) line.lineNameChangedAt = Date.now();
    line.lineName = name;
    return;
  }
  const next = { ...project(rows[0].name), spaceId: p.space, lineName: name };
  if (rows[0].nameChangedAt) next.nameChangedAt = rows[0].nameChangedAt;
  next.events[0].title = "创建主线「" + name + "」";
  w.repos.push(next);
  w.selection = { repoId: next.id, branchId: "main" };
}

export function moveBranch(w, from, p) {
  const to = members(w, spaceID(from)).find((r) => r.id === p.target);
  const source = pinBranchSlots(from);
  const branch = source.branches.find((b) => b.id === p.id);
  if (!to || to === from || !branch || branch.id === "main")
    throw Error("请选择同一故事的另一条主线");
  if (
    to.branches.some((b) => b.name === branch.name) ||
    [...to.branches, ...to.history].some((b) => b.id === branch.id)
  )
    throw Error("目标主线已有同名支线");
  const events = from.events.filter((e) => e.branch === branch.id);
  const statuses = new Set([...branch.tasks, ...branch.base].map((t) => t.status));
  for (const e of events) if (e.task) statuses.add(e.task.status);
  includeColumns(from, to, statuses);
  from.branches = source.branches.filter((b) => b !== branch);
  from.history = source.history;
  const target = pinBranchSlots(to);
  delete branch.parentTaskId;
  to.branches = [...target.branches, branch];
  to.history = target.history;
  to.events.push(...events);
  from.events = from.events.filter((e) => e.branch !== branch.id);
  if (w.selection?.repoId === from.id && w.selection.branchId === branch.id)
    w.selection = { repoId: to.id, branchId: branch.id };
}

// The first creation event remains in the log after edits, rescheduling or deletion.
// A legacy task with no timestamp must never acquire a guessed fork date.
export function creationGraph(repo) {
  const first = new Map();
  const history = new Map();
  const created = new Map();
  const added = new Map();
  const forks = new Map();
  // Recover real timestamps from earlier snapshots when an edit omitted one.
  // Task IDs are shared by the original and its legacy fork copies.
  for (const e of repo.events) {
    if (e.kind === "fork") forks.set(e.branch, forks.size);
    if (!e.task) continue;
    if (!added.has(e.task.id)) added.set(e.task.id, added.size);
    if (e.task.createdAt != null && !created.has(e.task.id))
      created.set(e.task.id, e.task.createdAt);
    if (e.branch === "main") continue;
    if (!first.has(e.branch)) first.set(e.branch, e.task.id);
    if (!history.has(e.branch)) history.set(e.branch, new Map());
    const tasks = history.get(e.branch);
    if (e.kind === "删除") tasks.delete(e.task.id);
    else tasks.set(e.task.id, e.task);
  }
  // A completed branch moves to history. Use fork order so its lane and its
  // siblings stay on the same side of the main line after the move.
  const archived = repo.history.filter((b) => b.state !== "deleted");
  const refs = [
    repo.branches[0],
    ...[...repo.branches.slice(1), ...archived].sort((a, b) => forks.get(a.id) - forks.get(b.id)),
  ];
  for (const branch of refs) {
    for (const task of branch.tasks ?? []) {
      if (task.createdAt != null && !created.has(task.id))
        created.set(task.id, task.createdAt);
    }
  }
  const keyFor = (id) => String(created.get(id) ?? "unknown");
  const keys = new Set();
  const active = new Set(repo.branches.map((b) => b.id));
  const colors = branchSlots(repo);
  const rows = refs.map((b, index) => {
    const merged = !active.has(b.id) && !b.state;
    const isMain = b.id === "main";
    const tasks = isMain || b.state === "completed"
      ? b.tasks : [...(history.get(b.id)?.values() ?? [])];
    const slots = {};
    for (const t of tasks) {
      const key = keyFor(t.id);
      keys.add(key);
      (slots[key] ??= []).push(t);
    }
    // Visual order within a shared time band follows creation, never board rank.
    for (const group of Object.values(slots)) {
      group.sort(
        (a, b) => (added.get(a.id) ?? added.size) - (added.get(b.id) ?? added.size),
      );
    }
    const firstID = first.get(b.id) ?? (!isMain ? branchTasks(b)?.[0]?.id : null);
    const forkKey = firstID == null ? null : keyFor(firstID);
    if (index !== 0 && forkKey) keys.add(forkKey);
    return {
      id: b.id,
      name: isMain ? lineName(repo) : b.name,
      index,
      colorSlot: colors.get(b.id),
      slots,
      forkKey,
      merged,
      completed: b.state === "completed",
    };
  });
  const dates = [...keys].sort((a, b) =>
    a === "unknown" ? -1 : b === "unknown" ? 1 : Number(a) - Number(b),
  );
  const order = (i) => (i % 2 ? -(i + 1) / 2 : i / 2);
  rows.sort((a, b) => order(a.index) - order(b.index));
  return { dates, rows };
}
