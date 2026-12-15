// Preserve the original JSON key order (used by sync hashes) and fields from
// other versions that the native view models do not interpret.
import { seed, parallelBranch } from "../src/model.js";
import { validate } from "../src/validate.js";
import { mergeWorkspace, stampTasks } from "./WorkspaceMerge.js";

const index = (rows = []) => new Map(rows.map((row) => [row.id, row]));
function task(value, old) {
  if (!old) return value;
  const next = { ...old, ...value };
  for (const key of ["assignee", "additionalAssignees", "tags"]) {
    if (!(key in value)) delete next[key];
  }
  if (value.assignee) next.assignee = { ...old.assignee, ...value.assignee };
  if (value.additionalAssignees) {
    next.additionalAssignees = value.additionalAssignees.map((entry, i) => ({
      ...old.additionalAssignees?.[i], ...entry,
    }));
  }
  if (value.tags) {
    const byName = new Map(old.tags?.map((tag) => [tag.name, tag]));
    next.tags = value.tags.map((tag) => ({ ...byName.get(tag.name), ...tag }));
  }
  return next;
}

function restoreLine(update, old, moved, events, integratedFrom, now) {
  const { line, eventOrder } = update;
  const reuse = new Set(update.reuseTasks);
  const branches = index(old?.branches), archives = index(old?.history), columns = index(old?.columns);
  const previous = new Map();
  for (const b of branches.values()) {
    if (!reuse.has(b.id)) previous.set(b.id, index(b.tasks));
  }
  const next = { ...old, ...line };
  if (line.columns) next.columns = line.columns.map((c) => ({ ...columns.get(c.id), ...c }));
  next.branches = line.branches.map((b) => {
    const prior = branches.get(b.id) ?? moved.get(b.id);
    const branch = { ...prior, ...b };
    if (!b.parentTaskId) delete branch.parentTaskId;
    if (reuse.has(b.id)) {
      branch.tasks = prior.tasks;
      return branch;
    }
    const tasks = previous.get(b.id) ?? index(prior?.tasks ?? old?.branches[0].tasks);
    if (b.base) branch.base = prior?.base ?? b.base.map((t) => task(t, tasks.get(t.id)));
    branch.tasks = b.tasks.map((t) => {
      const source = b.id === "main" && integratedFrom.get(t.id);
      return task(t, source ? previous.get(source)?.get(t.id) : tasks.get(t.id));
    });
    return branch;
  });
  next.history = line.history.map((h) => {
    const archive = { ...archives.get(h.id), ...h };
    if (h.tasks) archive.tasks = h.tasks.map((t) => task(t, previous.get(h.id)?.get(t.id)));
    return archive;
  });
  const appended = line.events.map((e) =>
    e.task ? { ...e, task: task(e.task, previous.get(e.branch)?.get(e.task.id)) } : e,
  );
  if (eventOrder) {
    const own = index(old.events);
    next.events = eventOrder.map((id) => own.get(id) ?? events.get(id));
  } else {
    next.events = [...(old?.events ?? []), ...appended];
  }
  return old ? stampTasks(old, next, now) : next;
}

export function commit(json, request) {
  const w = JSON.parse(json);
  const { selection, theme, order, updates, movedBranch, integratedFrom, now } = JSON.parse(request);
  const repos = index(w.repos);
  const moved = new Map(), events = new Map(), origins = new Map(Object.entries(integratedFrom));
  if (movedBranch) {
    const { repoId, branchId } = movedBranch;
    const source = repos.get(repoId);
    moved.set(branchId, source.branches.find((b) => b.id === branchId));
    for (const e of source.events) if (e.branch === branchId) events.set(e.id, e);
  }
  for (const update of updates) {
    const id = update.line.id;
    repos.set(id, restoreLine(update, repos.get(id), moved, events, origins, now));
  }
  w.repos = order.map((id) => repos.get(id));
  if (updates.length) validate(w.repos);
  w.selection = selection;
  if (theme !== undefined) w.theme = theme;
  return JSON.stringify(w);
}

// Only loading, backup compatibility and reconciliation cross this boundary.
export function run(json, request) {
  const p = JSON.parse(request);
  const w = json ? JSON.parse(json) : { repos: seed(p.today, parallelBranch), sync: {}, theme: "system" };
  switch (p.action) {
    case "preview": return JSON.stringify(validate(JSON.parse(p.content)));
    case "repos": return JSON.stringify(w.repos);
    case "sync":
      w.sync = p.sync;
      break;
    case "reconcile":
      return JSON.stringify(mergeWorkspace(JSON.parse(p.base), w.repos, JSON.parse(p.remote)));
    case "load":
    case "replace": {
      if (p.action === "replace") {
        w.repos = JSON.parse(p.content);
        if (!p.keepSelection) delete w.selection;
        w.sync = p.sync;
      }
      validate(w.repos);
      const selected = w.repos.find((r) => r.id === w.selection?.repoId);
      const line = selected ?? w.repos[0];
      const branch = selected?.branches.find((b) => b.id === w.selection?.branchId);
      w.selection = { repoId: line.id, branchId: branch?.id ?? "main" };
      break;
    }
    default: throw Error("未知工作区操作");
  }
  return JSON.stringify(w);
}
