import { columnDefinitions } from "../src/columns.js";
import { validate } from "../src/validate.js";

// A deadline and a board position each span two properties. Never combine
// the date from one edit with the time from another, or rank with another status.
const groups = {
  title: ["title"],
  notes: ["notes"],
  priority: ["priority"],
  assignee: ["assignee", "additionalAssignees"],
  tags: ["tags"],
  deadline: ["day", "due"],
  position: ["status", "rank"],
};
const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
const index = (rows) => new Map(rows.map((row) => [row.id, row]));
const changed = (keys, a, b) => keys.some((key) => !same(a[key], b[key]));
const edits = (branch, id) =>
  branch.taskEdits && Object.hasOwn(branch.taskEdits, id) ? branch.taskEdits[id] : {};

// Keep clocks off task values: legacy fork comparisons and event snapshots
// should still compare the actual task, not the device's edit bookkeeping.
export function stampTasks(previous, next, now = Date.now()) {
  if (previous === next) return next;
  const before = index(previous.branches);
  for (const branch of next.branches) {
    const old = before.get(branch.id);
    if (!old || old.tasks === branch.tasks) continue;
    const pending = index(old.tasks);
    const clocks = new Map(Object.entries(old.taskEdits ?? {}));
    for (const task of branch.tasks) {
      const prior = pending.get(task.id);
      pending.delete(task.id);
      if (prior === task) continue;
      const times = { ...edits(old, task.id) };
      if (!prior) {
        clocks.set(task.id, { added: now });
        continue;
      }
      for (const [field, keys] of Object.entries(groups)) {
        if (changed(keys, prior, task)) times[field] = now;
      }
      if (Object.keys(times).length) clocks.set(task.id, times);
    }
    for (const id of pending.keys()) clocks.set(id, { removed: now });
    if (clocks.size) branch.taskEdits = Object.fromEntries(clocks);
  }
  return next;
}

function structuralConflict() {
  throw Error("两端对故事或支线做了不兼容的修改，无法自动合并。两份数据均已保留。");
}

function combineRows(base, local, remote, resolve = structuralConflict) {
  const [b, l, r] = [base, local, remote].map(index);
  const result = [];
  for (const id of new Set([...r.keys(), ...l.keys()])) {
    const old = b.get(id),
      mine = l.get(id),
      theirs = r.get(id);
    const value =
      same(old, mine) || same(mine, theirs)
        ? theirs
        : same(old, theirs)
          ? mine
          : resolve(old, mine, theirs);
    if (value) result.push(value);
  }
  return result;
}

function timestamp(value) {
  if (value === undefined) return 0;
  if (!Number.isSafeInteger(value) || value <= 0) throw Error("修改时间无效，已停止合并。");
  return value;
}

export function mergeWorkspace(base, local, remote) {
  const stats = { localWins: 0, remoteWins: 0, ties: 0 };
  function useLocal(a, b) {
    if (!a || !b) throw Error("同一项修改缺少时间记录，无法判断先后。两份数据均已保留。");
    if (a === b) stats.ties++;
    else if (a > b) stats.localWins++;
    else stats.remoteWins++;
    return a > b;
  }

  function mergeBranch(before, mine, theirs) {
    if (!before || !mine || !theirs) structuralConflict();
    const metadata = new Map(Object.entries(theirs));
    for (const key of Object.keys(mine)) {
      if (key === "tasks" || key === "taskEdits") continue;
      if (same(before[key], mine[key])) continue;
      if (!same(before[key], theirs[key]) && !same(mine[key], theirs[key])) structuralConflict();
      metadata.set(key, mine[key]);
    }
    const [b, l, r] = [before, mine, theirs].map((branch) => index(branch.tasks));
    const clocks = new Map();
    const tasks = [];
    // New cards precede old ones. Keep the original relative order even if a
    // newer edit brings back a card deleted on the other device.
    const added = [...r.keys(), ...l.keys()].filter((id) => !b.has(id));
    const ids = new Set([
      ...added,
      ...b.keys(),
      ...Object.keys(theirs.taskEdits ?? {}),
      ...Object.keys(mine.taskEdits ?? {}),
    ]);
    for (const id of ids) {
      const old = b.get(id),
        left = l.get(id),
        right = r.get(id);
      const [prior, a, c] = [before, mine, theirs].map((branch) => edits(branch, id));
      if (!left && !right) {
        const removed = Math.max(timestamp(a.removed), timestamp(c.removed));
        if (removed) clocks.set(id, { removed });
        continue;
      }
      if (!left || !right) {
        const live = left ?? right,
          saved = left ? a : c;
        const removed = timestamp((left ? c : a).removed);
        let keep = !old;
        if (old && (!same(old, live) || !same(prior, saved))) {
          const latest = Math.max(
            0,
            ...Object.keys(groups)
              .filter((field) => saved[field] !== prior[field])
              .map((field) => timestamp(saved[field])),
          );
          keep = left ? useLocal(latest, removed) : !useLocal(removed, latest);
        }
        if (keep) {
          tasks.push(live);
          if (Object.keys(saved).length) clocks.set(id, saved);
        } else if (removed) clocks.set(id, { removed });
        continue;
      }
      if (!old && !same(left, right)) structuralConflict();
      const task = { ...right },
        times = { ...c };
      for (const [field, keys] of Object.entries(groups)) {
        const localTime = timestamp(a[field]),
          remoteTime = timestamp(c[field]);
        const localEdit = old && (changed(keys, old, left) || a[field] !== prior[field]);
        const remoteEdit = old && (changed(keys, old, right) || c[field] !== prior[field]);
        if (!localEdit) continue;
        const differs = changed(keys, left, right);
        const take =
          !remoteEdit ||
          (differs
            ? useLocal(
                a[field] !== prior[field] ? localTime : 0,
                c[field] !== prior[field] ? remoteTime : 0,
              )
            : localTime > remoteTime);
        if (!take) continue;
        for (const key of keys) {
          if (left[key] === undefined) delete task[key];
          else task[key] = left[key];
        }
        if (localTime) times[field] = localTime;
      }
      if (Object.keys(times).length) clocks.set(id, times);
      tasks.push(task);
    }
    const out = Object.fromEntries(metadata);
    out.tasks = tasks;
    if (clocks.size) out.taskEdits = Object.fromEntries(clocks);
    else delete out.taskEdits;
    return out;
  }

  function mergeField(b, l, r, field) {
    if (!b || !l || !r) structuralConflict();
    const key = field + "ChangedAt";
    if (same(l[field], b[field]) && l[key] === b[key]) return r;
    if (same(r[field], b[field]) && r[key] === b[key]) return l;
    const a = timestamp(l[key]),
      c = timestamp(r[key]);
    if (same(l[field], r[field])) return a > c ? l : r;
    return useLocal(l[key] !== b[key] ? a : 0, r[key] !== b[key] ? c : 0) ? l : r;
  }

  // The story name is duplicated on every line. Decide it once, including
  // lines created on the other device while the story was being renamed.
  function stories(lines) {
    const result = new Map();
    for (const { spaceId, id, name, nameChangedAt } of lines) {
      const key = spaceId ?? id;
      if (!result.has(key)) result.set(key, { id: key, name, nameChangedAt });
    }
    return [...result.values()];
  }
  const versions = [base, local, remote].map(validate);
  const namesByStory = index(
    combineRows(...versions.map(stories), (b, l, r) => mergeField(b, l, r, "name")),
  );
  const repos = combineRows(...versions, (b, l, r) => {
    const line = { ...mergeField(b, l, r, "lineName") };
    const order = mergeField(b, l, r, "columnOrder");
    if (order.columnOrder) {
      line.columnOrder = order.columnOrder;
      line.columnOrderChangedAt = order.columnOrderChangedAt;
    }
    if (b.columns || l.columns || r.columns) {
      line.columns = combineRows(...[b, l, r].map(columnDefinitions), (old, left, right) => {
        const name = mergeField(old, left, right, "name");
        const icon = mergeField(old, left, right, "icon");
        return {
          id: old.id, name: name.name, icon: icon.icon,
          nameChangedAt: name.nameChangedAt, iconChangedAt: icon.iconChangedAt,
        };
      });
    }
    line.branches = combineRows(b.branches, l.branches, r.branches, mergeBranch);
    line.history = combineRows(b.history, l.history, r.history);
    line.events = combineRows(b.events, l.events, r.events);
    return line;
  });
  const branchIds = new Set();
  for (const line of repos) {
    const story = namesByStory.get(line.spaceId ?? line.id);
    if (!story) structuralConflict();
    line.name = story.name;
    if (story.nameChangedAt) line.nameChangedAt = story.nameChangedAt;
    else delete line.nameChangedAt;
    const names = new Set();
    for (const branch of [...line.branches.slice(1), ...line.history]) {
      if (branchIds.has(branch.id)) structuralConflict();
      branchIds.add(branch.id);
    }
    for (const branch of line.branches.slice(1)) {
      if (names.has(branch.name)) structuralConflict();
      names.add(branch.name);
    }
  }
  return { content: JSON.stringify(validate(repos)), ...stats };
}
