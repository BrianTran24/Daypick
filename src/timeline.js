import { branchSlots } from "./branchColors.js";
import { add } from "./model.js";

// Branches share the main snapshot at fork time. A task enters its own lane
// only once that branch changes it. Keep a merged lane's final snapshot.
export function timeline(repo, today) {
  const active = new Map(repo.branches.map((b) => [b.id, b]));
  const refs = new Map([...active, ...repo.history.map((b) => [b.id, b])]);
  const lanes = new Map();
  for (const event of repo.events) {
    if (refs.get(event.branch)?.state === "deleted") continue;
    if (event.kind === "root" || event.kind === "fork") {
      lanes.set(event.branch, {
        ref: refs.get(event.branch),
        merged:
          !active.has(event.branch) &&
          refs.get(event.branch).state !== "completed",
        entries: new Map(),
      });
    }
    if (!event.task || event.branch === "main") continue;
    const entries = lanes.get(event.branch).entries;
    if (event.kind === "删除") entries.delete(event.task.id);
    else entries.set(event.task.id, event);
  }
  // Main can gain tasks during a merge without a separate task event.
  const main = lanes.get("main");
  if (main) {
    main.entries = new Map(
      main.ref.tasks.map((task) => [
        task.id,
        { task, title: task.title, branch: "main", kind: "当前任务" },
      ]),
    );
  }
  const colors = branchSlots(repo);
  const days = new Set([today]);
  const rows = [...lanes.values()].map(({ ref, merged, entries }, i) => {
    const slots = new Map();
    for (const entry of entries.values()) {
      const day = entry.task.day;
      days.add(day);
      if (!slots.has(day)) slots.set(day, []);
      slots.get(day).push(entry);
    }
    for (const group of slots.values())
      group.sort((a, b) => a.task.due - b.task.due);
    return {
      ref,
      merged,
      slots,
      order: i % 2 ? -(i + 1) / 2 : i / 2,
      index: i,
      colorSlot: colors.get(ref.id),
    };
  });
  // Short gaps retain a daily grid. Empty months do not allocate columns.
  const dates = [];
  for (const day of [...days].filter(Boolean).sort()) {
    const previous = dates.at(-1);
    if (previous && day <= add(previous, 4)) {
      for (let d = add(previous, 1); d < day; d = add(d, 1)) dates.push(d);
    }
    dates.push(day);
  }
  while (dates.length < (days.has("") ? 4 : 5))
    dates.push(add(dates.at(-1), 1));
  if (days.has("")) dates.push("");
  return { rows: rows.sort((a, b) => a.order - b.order), dates };
}

// Matching horizontal tangents where each curve meets a straight track.
function connector(x1, y1, x2, y2) {
  const dx = (x2 - x1) * 0.6;
  return `C${x1 + dx} ${y1} ${x2 - dx} ${y2} ${x2} ${y2}`;
}

// The spine and its connectors use the same coordinates as the card stacks.
// Split and join points are schematic, as only task deadlines have dates.
export function geometry({ rows, dates }, width, height) {
  const margin = rows.length > 1 ? 56 : 12,
    header = 48;
  const step = Math.max(143, (width - 2 * margin) / dates.length);
  const span = 2 * margin + dates.length * step;
  const compact = rows.length > 1 && height < 490;
  const single = compact ? 62 : 78;
  const stacked = compact ? 54 : 62;
  const stackHeight = (n) => n === 1 ? single : n * stacked + (n - 1) * 7;
  const tracks = rows.map((r) => {
    const n = Math.max(
      1,
      ...[...r.slots.values()].map((group) => group.length),
    );
    const first = dates.findIndex((d) => r.slots.has(d));
    const split = Math.min(first < 0 ? dates.length - 1 : first, r.index);
    return {
      ...r,
      split,
      first,
      size: stackHeight(n),
    };
  });
  const base = tracks.reduce((sum, r) => sum + r.size, 0);
  const spacing = Math.min(
    84,
    Math.max(
      18,
      (height - header - base - 32) / Math.max(1, tracks.length - 1),
    ),
  );
  const content = base + spacing * (tracks.length - 1);
  const body = Math.max(content + 32, height - header);
  let top = (body - content) / 2;
  for (const track of tracks) {
    track.y = top + track.size / 2;
    top += track.size + spacing;
  }
  const spine = tracks.find((r) => !r.index);
  const main = spine.y;
  for (const r of tracks) {
    if (!r.index) {
      r.path = "M0 " + main + " H" + (span - 12);
      continue;
    }
    const splitX = margin + step * r.split;
    // Bend in the column gap when the adjoining stacks are occupied.
    const previous = dates[r.split - 1];
    const before = spine.slots.has(previous) ? 9 : Math.min(54, step / 2);
    const after = r.first === r.split ? 12 : Math.min(80, step / 2);
    r.from = Math.max(9, splitX - before);
    r.to = span - 12;
    r.path = `M${r.from} ${main} `;
    const count = spine.slots.get(dates[r.split])?.length;
    if (count && after > 12) {
      // Stay in the gap until the connector clears the main stack.
      const dir = Math.sign(r.y - main);
      const turnY = main + dir * stackHeight(count) / 2;
      const end = splitX + after;
      const rise = (r.y - turnY) * 0.6;
      const startY = main + (turnY - main) * 0.55;
      r.path += `C${splitX} ${main} ${splitX} ${startY} ${splitX} ${turnY} `;
      r.path += `C${splitX} ${turnY + rise} ${end - after * 0.65} ${r.y} ${end} ${r.y}`;
    } else {
      r.path += connector(r.from, main, splitX + after, r.y);
    }
    if (r.merged) {
      const last = dates.at(-1);
      const out = span - margin - (r.slots.has(last) || spine.slots.has(last) ? 10 : 84);
      r.path += ` H${out} ` + connector(out, r.y, r.to, main);
    } else r.path += " H" + r.to;
  }
  return { tracks, span, step, margin, header, main, body, single, stacked };
}
