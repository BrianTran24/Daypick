import { branchSlots } from "./branchColors.js";

// A legacy fork stores a main-line snapshot for merging. Its IDs stay on the
// parent even when a copy has since been edited, reordered or marked complete.
function inheritedIDs(branch) {
  return new Set(branch.base?.map((task) => task.id));
}

export function branchTasks(branch) {
  if (!branch.base?.length) return branch.tasks;
  const inherited = inheritedIDs(branch);
  return branch.tasks.filter((task) => !inherited.has(task.id));
}

export function branchView(repo, branch) {
  const inherited = inheritedIDs(branch);
  const events = repo.events.filter(
    (entry) =>
      entry.branch === branch.id && !inherited.has(entry.task?.id),
  );
  // The selected branch is the only track. Its first event is its fork.
  const timeline = {
    ...repo,
    branches: [branch],
    history: [],
    events,
    colorSlots: branchSlots(repo),
  };
  return { events, timeline };
}

// The overview is a projection. References still point to the original tasks
// so editing a card never needs to copy it to the main line.
export function taskScope(repo, selected) {
  const tasks = [];
  const owners = new Map();
  const branches = selected.id === "main" ? repo.branches : [selected];
  for (const branch of branches) {
    for (const task of branchTasks(branch)) {
      if (owners.has(task.id)) continue;
      tasks.push(task);
      owners.set(task.id, branch);
    }
  }
  return { tasks, owners };
}

export function lineView(repo, repos = [repo]) {
  const inherited = new Map(
    repo.branches.map((branch) => [branch.id, inheritedIDs(branch)]),
  );
  // Completion removes the branch from the board, but keeps a frozen lane on
  // the creation graph. Older archives include copies of main-line tasks and
  // no longer have a base. The main log also covers tasks deleted since then.
  const completed = repo.history.filter((b) => b.state === "completed");
  const mainIDs = new Set();
  if (completed.length) {
    // A legacy fork can have moved between main lines in the same story.
    for (const line of repos) {
      if ((line.spaceId ?? line.id) !== (repo.spaceId ?? repo.id)) continue;
      for (const task of line.branches[0].tasks) mainIDs.add(task.id);
      for (const e of line.events) {
        if (e.branch === "main" && e.task) mainIDs.add(e.task.id);
      }
    }
    for (const b of completed) inherited.set(b.id, mainIDs);
  }
  const events = repo.events.filter(
    (entry) => !entry.task || !inherited.get(entry.branch)?.has(entry.task.id),
  );
  const timeline = {
    ...repo,
    history: completed.map((b) => ({
      ...b, tasks: b.tasks.filter((t) => !mainIDs.has(t.id)),
    })),
    colorSlots: branchSlots(repo),
    events: events.filter((entry) => inherited.has(entry.branch)),
  };
  return { events, timeline };
}
