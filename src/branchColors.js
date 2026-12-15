// Resolve legacy colors on the whole line, before projecting a single branch.
// Only structural edits need to pin the old slots in the saved workspace.
export function branchSlots(repo) {
  if (repo.colorSlots instanceof Map) return repo.colorSlots;
  return new Map(
    [...repo.branches, ...repo.history].map((b, i) => [
      b.id,
      b.id === "main" ? 0 : b.colorSlot ?? i,
    ]),
  );
}

export function nextBranchSlot(lines) {
  const used = new Set();
  for (const line of lines) {
    for (const slot of branchSlots(line).values()) used.add(slot);
  }
  let slot = 1;
  while (used.has(slot)) slot++;
  return slot;
}

export function pinBranchSlots(repo) {
  const pin = (b, slot) =>
    b.id === "main" || b.colorSlot != null ? b : { ...b, colorSlot: slot };
  return {
    ...repo,
    branches: repo.branches.map(pin),
    history: repo.history.map((b, i) => pin(b, repo.branches.length + i)),
  };
}

const palette = [
  "var(--action)",
  "var(--link1)",
  "var(--link3)",
  "var(--indigo)",
  "var(--link2)",
];

export function branchColor(slot) {
  if (slot < palette.length) return palette[slot];
  // Extend the palette without cycling back to the main line's orange.
  const hue = 65 + ((45 + (slot - palette.length) * 177.508) % 295);
  return `hsl(${hue} 56% var(--branch-lightness))`;
}
