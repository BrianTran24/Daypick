import { branchColor, branchSlots } from "./branchColors.js";

export const row = 62;
const x = (i) => 26 + i * 28;

// A fork starts at the main line. Each subsequent change joins the latest
// node in its own lane. A merge adds a second parent on the source lane.
export function layout(repo) {
  const refs = new Map(
    [...repo.branches, ...repo.history].map((b) => [b.id, b]),
  );
  const slots = branchSlots(repo);
  const root = repo.events[0]?.branch ?? "main";
  const lanes = new Map([[root, 0]]),
    tips = new Map(),
    edges = [];
  const nodes = repo.events.map((entry, i) => {
    // A main-only history omits the source fork of a merge.
    const branch = lanes.has(entry.source) ? entry.source : entry.branch;
    if (entry.kind === "fork" && branch !== root) lanes.set(branch, lanes.size);
    const lane = lanes.get(branch);
    const color = branchColor(slots.get(branch));
    const onMain = entry.kind === "fork" || entry.kind === "merge";
    const node = {
      entry,
      x: x(onMain ? 0 : lane),
      y: (repo.events.length - i - 0.5) * row,
      ref: refs.get(branch),
      color,
      lane,
    };
    function connect(id) {
      const parent = tips.get(id);
      if (parent)
        edges.push({
          from: parent,
          to: node,
          color: branchColor(slots.get(id)),
        });
      tips.set(id, node);
    }
    if (onMain && branch !== root) connect(root);
    connect(branch);
    return node;
  });
  return {
    nodes: nodes.reverse(),
    edges,
    width: x(lanes.size - 1) + 30,
    height: nodes.length * row,
  };
}
export function path(a, b) {
  const dy = Math.min(29, (a.y - b.y) * 0.48);
  if (a.x === b.x) return "M" + a.x + " " + a.y + "V" + b.y;
  if (a.x === x(0))
    return `M${a.x} ${a.y} C${a.x} ${a.y - dy} ${b.x} ${a.y - dy} ${b.x} ${a.y - 2 * dy} V${b.y}`;
  return `M${a.x} ${a.y} V${b.y + 2 * dy} C${a.x} ${b.y + dy} ${b.x} ${b.y + dy} ${b.x} ${b.y}`;
}
