// Numeric IDs keep existing tasks, fork snapshots and completion semantics intact.
// Only customized boards need to store column definitions.
export const defaultColumns = [
  { id: 0, name: "待处理", icon: "clock" },
  { id: 1, name: "进行中", icon: "chevron.forward.2" },
  { id: 2, name: "已完成", icon: "checkmark" },
];
export const columnIcons = [
  "clock", "chevron.forward.2", "checkmark", "list.bullet",
  "tray", "flag", "star", "bookmark",
  "lightbulb", "hammer", "magnifyingglass", "eye",
  "pause", "hourglass", "calendar", "paperplane",
];
export const columnsFor = (repo) => repo.columns ?? defaultColumns;
export const columnFor = (repo, status) => columnsFor(repo).find((c) => c.id === status);

export function checkColumns(columns) {
  if (!Array.isArray(columns) || columns.length < defaultColumns.length)
    throw Error("看板列表不完整");
  const ids = new Set(), names = new Set();
  for (const [i, column] of columns.entries()) {
    const { id, name, icon } = column ?? {};
    if (!Number.isSafeInteger(id) || id < 0 || ids.has(id) ||
        (i < defaultColumns.length && id !== i)) throw Error("无效的看板列");
    if (typeof name !== "string" || !name.trim() || name !== name.trim() ||
        /[\r\n]/.test(name)) throw Error("请填写列表名称");
    if (names.has(name.toLowerCase())) throw Error("列表名称已存在");
    if (!columnIcons.includes(icon)) throw Error("请选择列表图标");
    ids.add(id);
    names.add(name.toLowerCase());
  }
  return ids;
}

export function saveColumn(repo, { id, name, icon }) {
  const columns = [...columnsFor(repo)];
  const now = Date.now();
  const title = name.trim();
  if (id == null) {
    // Independent offline additions must not share an ID just because both were fourth.
    // Reserve the low remainder for a stable rotation of the five custom tints.
    const random = parseInt(crypto.randomUUID().replaceAll("-", "").slice(0, 12), 16);
    const key = random * 5 + 3 + (columns.length - 3) % 5;
    columns.push({ id: key, name: title, icon, nameChangedAt: now, iconChangedAt: now });
  } else {
    const index = columns.findIndex((c) => c.id === id);
    if (index < 0) throw Error("请选择有效的看板列");
    const old = columns[index];
    if (old.name === title && old.icon === icon) return repo;
    const next = { ...old, name: title, icon };
    if (title !== old.name) next.nameChangedAt = now;
    if (icon !== old.icon) next.iconChangedAt = now;
    columns[index] = next;
  }
  checkColumns(columns);
  return { ...repo, columns };
}

// Carry only the definitions referenced by transferred tasks and their snapshots.
export function includeColumns(from, to, statuses) {
  const missing = columnsFor(from).filter((c) => statuses.has(c.id) && !columnFor(to, c.id));
  if (!missing.length) return;
  const columns = [...columnsFor(to), ...missing];
  checkColumns(columns);
  to.columns = columns;
}
