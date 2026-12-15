import { columnFor, defaultColumns } from "./columns.js";
import { nextBranchSlot, pinBranchSlots } from "./branchColors.js";

export const pad = (v) => String(v).padStart(2, "0");
export const dateKey = (d) =>
  [d.getFullYear(), pad(d.getMonth() + 1), pad(d.getDate())].join("-");
export const date = (s) => new Date(s + "T12:00:00");
export function add(s, days) {
  const d = date(s);
  d.setDate(d.getDate() + days);
  return dateKey(d);
}
export const monday = (s) => add(s, -((date(s).getDay() + 6) % 7));
export const time = (m) => pad(Math.floor(m / 60)) + ":" + pad(m % 60);
export const fromTime = (s) => Number(s.slice(0, 2)) * 60 + Number(s.slice(3));
export const uid = () => crypto.randomUUID();
export const states = defaultColumns.map((c) => c.name);
export const blank = (title = "", day = "", due = 1439) => ({
  id: uid(),
  createdAt: Date.now(),
  title,
  day,
  due,
  status: 0,
  priority: 1,
  notes: "",
  rank: 0,
});
export const project = (name, tasks = []) => ({
  id: uid(),
  name,
  branches: [{ id: "main", name: "任务", tasks }],
  history: [],
  events: [
    {
      id: uid(),
      branch: "main",
      kind: "root",
      title: "创建空间「" + name + "」",
    },
    ...tasks.map((task) => event("main", "新增", task)),
  ],
});
function event(branch, kind, task) {
  return { id: uid(), branch, kind, title: task.title, task };
}
export const fork = (repo, name) => ({
  id: uid(),
  name,
  base: repo.branches[0].tasks,
  tasks: repo.branches[0].tasks,
});
export function withBranch(repo, name, parentTaskId) {
  const b = fork(repo, name);
  if (parentTaskId !== undefined) {
    if (!repo.branches[0].tasks.some((t) => t.id === parentTaskId))
      throw Error("请选择当前空间的任务");
    b.parentTaskId = parentTaskId;
  }
  return appendBranch(repo, b, "从任务创建分支");
}
export function parallelBranch(repo, name) {
  return appendBranch(
    repo,
    { id: uid(), name, tasks: [], base: [], parallel: true },
    "创建支线",
  );
}
function appendBranch(repo, b, title) {
  const line = pinBranchSlots(repo);
  return {
    ...line,
    branches: [...line.branches, { ...b, colorSlot: nextBranchSlot([line]) }],
    events: [
      ...repo.events,
      {
        id: uid(),
        branch: b.id,
        kind: "fork",
        title: title + "「" + b.name + "」",
      },
    ],
  };
}
export const ordered = (tasks, status) =>
  tasks.filter((t) => t.status === status).sort((a, b) => a.rank - b.rank);
export function moveCard(repo, branchId, t, status, beforeId, scope) {
  const branch = repo.branches.find((b) => b.id === branchId);
  if (!columnFor(repo, status)) throw Error("请选择有效的看板列");
  const column = ordered(scope?.tasks ?? branch.tasks, status);
  const target = column.filter((v) => v.id !== t.id);
  let index = target.findIndex((v) => v.id === beforeId);
  if (index < 0) index = target.length;
  if (column[index]?.id === t.id) return repo;
  const left = target[index - 1]?.rank,
    right = target[index]?.rank;
  const rank =
    left == null
      ? (right ?? 1) - 1
      : right == null
        ? left + 1
        : (left + right) / 2;
  if (left != null && right != null && !(left < rank && rank < right)) {
    // Parallel inserts can share a rank after merging. Only re-space a
    // column when there is no usable midpoint at the requested position.
    const offset = t.rank === index * 2 - 1 ? 1 : 0;
    // Only re-space visible cards on their owning branch, never fork copies.
    const ranks = new Map(target.map((v, i) => [v.id, i * 2 + offset]));
    repo = {
      ...repo,
      branches: repo.branches.map((b) => {
        const affected = (v) =>
          ranks.has(v.id) && (scope ? scope.owners.get(v.id) === b : b === branch);
        if (!b.tasks.some(affected)) return b;
        const tasks = b.tasks.map((v) =>
          affected(v) ? { ...v, rank: ranks.get(v.id) } : v,
        );
        return { ...b, tasks };
      }),
    };
    return record(repo, branchId, {
      ...t,
      status,
      rank: index * 2 - 1 + offset,
    });
  }
  return record(repo, branchId, { ...t, status, rank });
}
export function record(repo, branchId, task, remove = false, placement) {
  const b = repo.branches.find((v) => v.id === branchId);
  const old = b.tasks.find((t) => t.id === task.id);
  // An edit can arrive from a client that omitted the original creation time.
  if (old?.createdAt != null && old.createdAt !== task.createdAt)
    task = { ...task, createdAt: old.createdAt };
  if (old && !columnFor(repo, task.status)) throw Error("请选择有效的看板列");
  if (!remove && equal(old, task)) return repo;
  if (!old) {
    // Only an explicit column entry point can override the default for new tasks.
    const status = placement?.status ?? 0;
    if (!columnFor(repo, status)) throw Error("请选择有效的看板列");
    task = {
      ...task,
      createdAt: task.createdAt ?? Date.now(),
      status,
      rank: (ordered(placement?.tasks ?? b.tasks, status)[0]?.rank ?? 1) - 1,
    };
  }
  const kind = remove
    ? "删除"
    : !old
      ? "新增"
      : old.status !== task.status
        ? "移至" + columnFor(repo, task.status).name
        : old.rank !== task.rank
          ? "调整顺序"
          : "编辑";
  const tasks = remove
    ? b.tasks.filter((t) => t.id !== task.id)
    : old
      ? b.tasks.map((t) => (t === old ? task : t))
      : [task, ...b.tasks];
  return {
    ...repo,
    branches: repo.branches.map((v) => (v === b ? { ...b, tasks } : v)),
    events: [...repo.events, event(b.id, kind, task)],
  };
}
// Existing snapshot importers use the legacy seed format. New clients supply
// parallelBranch so a new workspace starts with independent lines.
export function seed(today, createLine = withBranch) {
  const week = monday(today);
  const make = (title, d, h, priority, status, rank, notes = "") => ({
    ...blank(title, d == null ? "" : add(week, d), h * 60),
    priority,
    status,
    rank,
    notes,
  });
  const review = make(
    "首页改版评审",
    0,
    15,
    0,
    1,
    0,
    "对比两版布局，确认首屏信息层级",
  );
  let repo = project("设计工作室", [
    make("梳理版本需求", 0, 10, 1, 2, 1),
    make("整理用户访谈", 0, 11, 0, 2, 0),
    review,
    make("设计交接", 2, 17, 1, 0, 2),
  ]);
  repo = record(repo, "main", make("编写交互动效规范", 2, 16, 1, 0, 0));
  const motion = repo.branches[0].tasks[0];
  repo = moveCard(repo, "main", motion, 1);
  repo = createLine(repo, "首页探索", review.id);
  const first = repo.branches.at(-1).id;
  repo = record(repo, first, make("对比两版首屏", 3, 14, 0, 0, 0));
  const sample = make("确认印刷样张", 1, 16, 1, 0, 0);
  repo = record(repo, "main", sample);
  repo = createLine(repo, "品牌升级", sample.id);
  const second = repo.branches.at(-1).id;
  repo = record(repo, second, make("制作品牌色板", 3, 10, 1, 0, 0));
  repo = record(repo, first, make("收集试用反馈", 4, 15, 1, 0, 0));
  repo = record(
    repo,
    "main",
    make("更新组件库", 1, 11, 0, 0, 0, "补全表单组件的深色样式"),
  );
  repo = record(repo, second, make("导出品牌图标", 4, 17, 2, 0, 0));
  repo = record(repo, "main", make("写周报", 4, 18, 2, 0, 0));
  return [
    repo,
    project("旅行计划", [
      make("比较往返车票", 5, 16, 1, 0, 0),
      make("预订民宿", 6, 14, 0, 0, 1),
    ]),
  ];
}
const equal = (a, b) => JSON.stringify(a) === JSON.stringify(b);
export function compare(main, branch) {
  const before = new Map(branch.base.map((t) => [t.id, t]));
  const edits = new Map(branch.tasks.map((t) => [t.id, t]));
  const current = new Map(main.map((t) => [t.id, t]));
  const changes = [];
  for (const id of new Set([...before.keys(), ...edits.keys()])) {
    const base = before.get(id),
      local = edits.get(id),
      target = current.get(id);
    if (equal(local, base) || equal(local, target)) continue;
    changes.push({
      id,
      base,
      local,
      target,
      kind: !local ? "删除" : !base ? "新增" : "修改",
      conflict: !equal(base, target),
    });
  }
  return changes;
}
export function integrate(repo, branch, choices) {
  const line = pinBranchSlots(repo);
  const [main, ...rest] = line.branches;
  const source = rest.find((b) => b.id === branch.id);
  if (!source) throw Error("请选择有效分支");
  const tasks = new Map(main.tasks.map((t) => [t.id, t]));
  const changes = compare(main.tasks, branch);
  let count = 0;
  for (const { id, conflict, local } of changes) {
    if (conflict && !["main", "branch"].includes(choices[id]))
      throw new Error("请选择冲突版本");
    if (conflict && choices[id] === "main") continue;
    if (local) tasks.set(id, local);
    else tasks.delete(id);
    count++;
  }
  return {
    ...repo,
    branches: [
      { ...main, tasks: [...tasks.values()] },
      ...rest.filter((b) => b.id !== branch.id),
    ],
    history: [
      { id: branch.id, name: branch.name, count, colorSlot: source.colorSlot },
      ...line.history,
    ],
    events: [
      ...repo.events,
      {
        id: uid(),
        branch: "main",
        source: branch.id,
        kind: "merge",
        title: "合并「" + branch.name + "」到空间任务",
        count,
      },
    ],
  };
}
// Partition connected overlap groups, assigning a free lane to each appointment.
export function lanes(items) {
  const out = [];
  let ends = [],
    group = [],
    end = 0;
  for (const t of [...items].sort((a, b) => a.start - b.start)) {
    if (t.start >= end) {
      ends = [];
      group = [];
    }
    let lane = ends.findIndex((v) => v <= t.start);
    if (lane < 0) lane = ends.length;
    ends[lane] = t.start + t.len;
    end = Math.max(end, ends[lane]);
    const cell = { task: t, lane };
    group.push(cell);
    for (const member of group) member.total = ends.length;
    out.push(cell);
  }
  return out;
}

// Keep older workspaces byte-for-byte intact when only the UI wording changes.
export const scopeName = (ref) => (ref.id === "main" ? "任务" : ref.name);
export function eventTitle(entry) {
  if (entry.kind === "root")
    return entry.title.replace(/^创建事务/, "创建空间");
  if (entry.kind === "fork")
    return entry.title.replace(/^从主线创建/, "从任务创建分支");
  if (entry.kind === "merge")
    return entry.title.replace(/到主线$/, "到空间任务");
  return entry.title;
}
export const archiveLabel = (ref) =>
  ref.state === "completed"
    ? "已完成"
    : ref.state === "deleted"
      ? "已删除"
      : "已合并";

export function closeBranch(repo, id, state, completeAll) {
  const line = pinBranchSlots(repo);
  const branch = line.branches.find((b) => b.id === id);
  if (!branch || id === "main" || !["completed", "deleted"].includes(state))
    throw Error("请选择有效分支");
  const pending = branch.tasks.filter((t) => t.status !== 2);
  if (
    pending.length &&
    completeAll !== true &&
    !(state === "deleted" && completeAll === false)
  )
    throw Error("请确认如何处理未完成任务");

  const events = [...repo.events];
  let rank = ordered(branch.tasks, 2).at(-1)?.rank ?? -1;
  const tasks = branch.tasks.map((t) => {
    if (!completeAll || t.status === 2) return t;
    const done = { ...t, status: 2, rank: ++rank };
    events.push(event(id, "移至" + columnFor(repo, 2).name, done));
    return done;
  });
  const completed = state === "completed";
  const archive = {
    id, name: branch.name, state, count: tasks.length, colorSlot: branch.colorSlot,
  };
  if (completed) archive.tasks = tasks;
  events.push({
    id: uid(),
    branch: id,
    kind: state,
    title: (completed ? "完成" : "删除") + "分支「" + branch.name + "」",
  });
  return {
    ...repo,
    branches: line.branches.filter((b) => b.id !== id),
    history: [archive, ...line.history],
    events,
  };
}

// Only translate generated history labels, never user-authored task titles.
export function storyEventTitle(entry) {
  if (entry.task) return entry.title;
  return eventTitle(entry)
    .replace(/^创建空间/, "创建故事")
    .replace(/^从任务创建分支/, "创建支线")
    .replace(/^(合并|完成|删除)分支/, "$1支线")
    .replace(/到空间任务$/, "到主线");
}

export const lineLabel = (ref) => (ref.id === "main" ? "主线" : ref.name);
