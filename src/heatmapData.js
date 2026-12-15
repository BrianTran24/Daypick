import { add, monday } from "./model.js";

// Calendar weeks run down the grid. Local date arithmetic keeps DST days intact.
export function heatmap(tasks, year, priority = -1) {
  const groups = new Map();
  for (const t of tasks) {
    if (priority !== -1 && t.priority !== priority) continue;
    if (!groups.has(t.day)) groups.set(t.day, []);
    groups.get(t.day).push(t);
  }
  const start = year + "-01-01",
    last = year + "-12-31";
  const cells = [];
  let count = 0;
  for (let d = monday(start); d.length === 10 && d <= last; d = add(d, 1)) {
    const n = d < start ? 0 : groups.get(d)?.length || 0;
    count += n;
    cells.push({ day: d < start ? "" : d, count: n });
  }
  return { cells, count, groups, weeks: Math.ceil(cells.length / 7) };
}
