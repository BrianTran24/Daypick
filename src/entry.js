import { add, date, dateKey, pad, time } from "./model.js";

// Stored values remain stable even though the menus run from low to high.
export const priorities = ["高", "中", "低"];
export const priorityOrder = [...priorities.keys()].reverse();

export function stamp(t, today) {
  if (!t.day) return "无截止时间";
  let d = t.day.replaceAll("-", "/");
  if (today) {
    if (t.day === today) d = "今天";
    else if (t.day === add(today, 1)) d = "明天";
    else if (t.day.slice(0, 4) === today.slice(0, 4)) d = d.slice(5);
  }
  return d + " " + time(t.due);
}

// Creation is stricter than editing or loading an older workspace.
export function creationError(entry, day, due) {
  if (entry.error || !entry.title) return entry.error || "请输入任务名称";
  if (!day) return "请设置截止时间";
  if (
    typeof day !== "string" ||
    !/^\d{4}-\d{2}-\d{2}$/.test(day) ||
    dateKey(date(day)) !== day ||
    !Number.isInteger(due) ||
    due < 0 ||
    due >= 1440
  )
    return "请输入有效的截止时间";
}

// Read only trailing tokens so a date or priority inside a title stays intact.
export function parseEntry(raw, today) {
  const [head, ...notes] = raw.split(/\s+\/\/(.*)/s);
  const parts = head.trim().split(/\s+/);
  let day, due, priority;
  while (parts.length > 1) {
    const token = parts.at(-1);
    if (priority == null && priorities.includes(token)) {
      priority = priorities.indexOf(token);
    } else if (priority == null && /^[pP!！][123]$/.test(token)) {
      // Keep existing shortcuts readable when pasting older entries.
      priority = Number(token[1]) - 1;
    } else if (due == null && /^\d{1,2}[:：]\d{1,2}$/.test(token)) {
      const [h, m] = token.split(/[:：]/).map(Number);
      if (h > 23 || m > 59) return { error: "请输入有效时间，例如 18:30" };
      due = h * 60 + m;
    } else if (!day && ["今天", "明天", "后天"].includes(token)) {
      day = add(today, ["今天", "明天", "后天"].indexOf(token));
    } else if (!day && /^(?:\d{4}[-/])?\d{1,2}[-/]\d{1,2}$/.test(token)) {
      const [d, m, y] = token.split(/[-/]/).reverse();
      day = [y || today.slice(0, 4), pad(m), pad(d)].join("-");
      if (dateKey(date(day)) !== day)
        return { error: "日期无效，请检查年月日" };
    } else break;
    parts.pop();
  }
  return {
    title: parts.join(" "),
    notes: notes.join("").trim(),
    priority,
    day,
    due,
  };
}
