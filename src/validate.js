import { checkColumns, columnDefinitions, defaultColumns } from "./columns.js";
import { date, dateKey } from "./model.js";

export function validMember(value) {
  return value && Object.keys(value).length === 2 && Number.isSafeInteger(value.id) && value.id > 0 &&
    typeof value.login === "string" && /^[a-z0-9][a-z0-9_-]{0,99}$/i.test(value.login);
}

export function validMembers(members) {
  return Array.isArray(members) && members.every(validMember) &&
    new Set(members.map((member) => member.id)).size === members.length;
}

function validAssignment(task) {
  if (task.additionalAssignees === undefined)
    return task.assignee === undefined || validMember(task.assignee);
  return Array.isArray(task.additionalAssignees) &&
    validMembers([task.assignee, ...task.additionalAssignees]);
}

export function validAuthor(value) {
  return value && Object.keys(value).length === 1 && (value.github !== undefined
    ? validMember(value.github)
    : typeof value.localName === "string" && value.localName.trim() &&
      value.localName.length <= 120 && !/[\x00-\x1f\x7f]/.test(value.localName));
}

export function validTags(tags) {
  return (
    Array.isArray(tags) &&
    tags.every(
      (tag) =>
        typeof tag?.name === "string" &&
        tag.name.trim() &&
        ["red", "orange", "yellow", "green", "teal", "blue", "purple", "pink"].includes(tag.color),
    ) &&
    new Set(tags.map((tag) => tag.name.trim().toLowerCase())).size === tags.length
  );
}

export function validate(repos) {
  const check = (ok) => {
    if (!ok) throw Error("工作区数据不完整，已停止载入。");
  };
  const text = (v) => typeof v === "string" && !!v;
  const unique = (arr) =>
    Array.isArray(arr) &&
    arr.every((v) => v && text(v.id)) &&
    new Set(arr.map((v) => v.id)).size === arr.length;
  const validTask = (t, statuses) =>
    t &&
    text(t.id) &&
    text(t.title) &&
    validAssignment(t) &&
    (t.tags === undefined || validTags(t.tags)) &&
    (t.createdAt === undefined ||
      (Number.isSafeInteger(t.createdAt) && t.createdAt > 0)) &&
    typeof t.notes === "string" &&
    statuses.has(t.status) &&
    [0, 1, 2].includes(t.priority) &&
    Number.isFinite(t.rank) &&
    (t.day === "" ||
      (/^\d{4}-\d\d-\d\d$/.test(t.day) && dateKey(date(t.day)) === t.day)) &&
    Number.isInteger(t.due) &&
    t.due >= 0 &&
    t.due < 1440;
  check(unique(repos) && repos.length);
  const spaces = new Map();
  for (const r of repos) {
    const statuses = checkColumns(columnDefinitions(r));
    if (r.columnOrder !== undefined || r.columnOrderChangedAt !== undefined) {
      const order = r.columnOrder;
      check(Array.isArray(order) && order.every((id) => statuses.has(id)) &&
        new Set(order).size === order.length && defaultColumns.every((c) => order.includes(c.id)));
      check(Number.isSafeInteger(r.columnOrderChangedAt) && r.columnOrderChangedAt > 0);
    }
    const task = (t) => validTask(t, statuses);
    if (r.spaceId !== undefined) check(text(r.spaceId));
    if (r.lineName !== undefined) check(text(r.lineName));
    const key = r.spaceId ?? r.id;
    if (!spaces.has(key)) spaces.set(key, { name: r.name, lines: new Set() });
    const group = spaces.get(key);
    check(group.name === r.name && !group.lines.has(r.lineName ?? "默认主线"));
    group.lines.add(r.lineName ?? "默认主线");
    check(
      text(r.name) &&
        unique(r.branches) &&
        r.branches[0]?.id === "main" &&
        unique(r.history) &&
        unique(r.events),
    );
    const refs = [...r.branches, ...r.history];
    check(unique(refs) && refs.every((b) => text(b.name)));
    for (const b of refs) {
      if (b.colorSlot !== undefined)
        check(Number.isSafeInteger(b.colorSlot) && b.colorSlot > 0);
    }
    for (const b of r.branches) {
      // Deleted parent tasks leave existing branches available for reassignment.
      if (b.parentTaskId !== undefined)
        check(b.id !== "main" && text(b.parentTaskId));
      check(unique(b.tasks) && b.tasks.every(task));
      if (b.id !== "main") check(unique(b.base) && b.base.every(task));
    }
    const closed = new Map();
    for (const b of r.history) {
      if (b.state == null) continue; // Earlier merge records have no state.
      check(["completed", "deleted"].includes(b.state));
      if (b.state === "completed")
        check(
          unique(b.tasks) && b.tasks.every((t) => task(t) && t.status === 2),
        );
      closed.set(b.id, b.state);
    }
    const ids = new Set(refs.map((b) => b.id));
    const known = new Set();
    for (const e of r.events) {
      check(text(e.title) && text(e.kind) && ids.has(e.branch));
      if (e.author !== undefined) check(validAuthor(e.author));
      if (e.kind === "root" || e.kind === "fork") {
        check(
          !known.has(e.branch) &&
            (e.kind === "root" ? e.branch === "main" : known.has("main")),
        );
        known.add(e.branch);
      } else if (e.kind === "merge")
        check(known.has(e.source) && e.branch === "main");
      else if (e.kind === "completed" || e.kind === "deleted") {
        check(closed.get(e.branch) === e.kind && !e.task && !e.source);
        closed.delete(e.branch);
      } else check(task(e.task) && !e.source);
      check(known.has(e.branch));
    }
    check(known.size === ids.size && !closed.size);
  }
  return repos;
}
