// Only data and operations cross this boundary. SwiftUI owns the entire interface.
import {
  project,
  seed,
  withBranch,
  parallelBranch,
  record,
  blank,
  moveCard,
  closeBranch,
  compare,
  integrate,
  storyEventTitle,
} from "../src/model.js";
import { includeColumns, moveColumn, saveColumn } from "../src/columns.js";
import { nextBranchSlot } from "../src/branchColors.js";
import { branchView, lineView, taskScope } from "../src/branchView.js";
import { creationError, parseEntry } from "../src/entry.js";
import { creationGraph, manageSpace, moveBranch } from "./Parallel.js";
import { mergeWorkspace, stampTasks } from "./WorkspaceMerge.js";
import { validate, validAuthor, validMembers, validTags } from "../src/validate.js";

function assigned(task, { assignees, assignee, collaborators }) {
  if (assignees === undefined && assignee === undefined) return;
  const members = assignees === undefined ? (assignee === null ? [] : [assignee]) : assignees;
  if (!validMembers(members)) throw Error("负责人无效，请重新选择。");

  // A previous assignment can stay on a task after a collaborator leaves.
  // Only members of the connected repository can be added to it.
  if (members.length && (assignees !== undefined || collaborators !== undefined)) {
    const allowed = new Map((collaborators ?? []).map((user) => [user.id, user.login]));
    const previous = [task.assignee, ...(task.additionalAssignees ?? [])];
    for (const { id, login } of members) {
      if (allowed.get(id) !== login && !previous.some((old) => old?.id === id && old.login === login))
        throw Error("负责人不在当前仓库的协作者名单中，请重新选择。");
    }
  }

  // Preserve the single-person format for old snapshots and unchanged edits.
  const clean = members.map(({ id, login }) => ({ id, login }));
  if (clean.length) task.assignee = clean[0];
  else delete task.assignee;
  if (clean.length > 1) task.additionalAssignees = clean.slice(1);
  else delete task.additionalAssignees;
}

function tagged(task, tags) {
  if (tags === undefined) return task;
  if (!validTags(tags)) throw Error("请检查标签名称和颜色");
  // An empty selection must not turn an unchanged legacy task into a merge edit.
  if (tags.length) task.tags = tags;
  else delete task.tags;
  return task;
}

export function run(json, request) {
  const p = JSON.parse(request);
  if (p.action === "parse") return JSON.stringify(parseEntry(p.name, p.today));
  const w = json
    ? JSON.parse(json)
    : { repos: seed(p.today, parallelBranch), sync: {}, theme: "system" };
  if (p.action === "load") validate(w.repos);
  const r = w.repos.find((x) => x.id === w.selection?.repoId) || w.repos[0];
  const b =
    r.branches.find((x) => x.id === w.selection?.branchId) || r.branches[0];
  const select = (repoId, branchId = "main") =>
    (w.selection = { repoId, branchId });
  // Attribute only events produced by this mutation. Imported and merged histories
  // keep their original authors, including older entries without attribution.
  const update = (next, previous = r) => {
    if (p.author !== undefined) {
      if (!validAuthor(p.author)) throw Error("更新人无效，请检查协作设置。");
      for (const event of next.events.slice(previous.events.length)) {
        event.author = p.author;
      }
    }
    w.repos[w.repos.indexOf(previous)] = stampTasks(previous, next);
  };
  const storyLine = (id) => {
    const line = w.repos.find((x) => x.id === id);
    if (!line || (line.spaceId ?? line.id) !== (r.spaceId ?? r.id))
      throw Error("请选择当前故事的主线");
    return line;
  };
  const scope =
    b.id === "main" && ["edit", "remove", "move", "schedule"].includes(p.action)
      ? taskScope(r, b)
      : null;
  const owner = scope?.owners.get(p.id) ?? b;
  const task = () => {
    const t = owner.tasks.find((t) => t.id === p.id);
    if (!t) throw Error("任务已变更，请重新选择。");
    return t;
  };
  switch (p.action) {
    case "load":
      select(r.id, b.id);
      break;
    case "select":
      if (
        !w.repos.some(
          (x) =>
            x.id === p.repo &&
            x.branches.some((line) => line.id === (p.branch ?? "main")),
        )
      )
        throw Error("所选主线或支线已不存在");
      select(p.repo, p.branch);
      break;
    case "theme":
      w.theme = p.name;
      break;
    case "project": {
      if (w.repos.some((x) => x.name === p.name)) throw Error("故事名称已存在");
      const next = project(p.name);
      w.repos.push(next);
      select(next.id);
      break;
    }
    case "renameSpace":
    case "deleteSpace":
    case "newLine":
    case "renameLine":
      manageSpace(w, p);
      break;
    case "moveBranch":
      moveBranch(w, storyLine(p.repo ?? r.id), p);
      validate(w.repos);
      break;
    case "branch": {
      const line = storyLine(p.repo ?? r.id);
      if (line.branches.slice(1).some((x) => x.name === p.name))
        throw Error("支线名称已存在");
      // Older callers can still restore task-linked snapshots. All new lines run independently.
      const next =
        p.parentTaskId === undefined
          ? parallelBranch(line, p.name)
          : withBranch(line, p.name, p.parentTaskId);
      // Branches can move between main lines in one story without changing hue.
      const lines = w.repos.filter((x) => (x.spaceId ?? x.id) === (line.spaceId ?? line.id));
      if (lines.length > 1) next.branches.at(-1).colorSlot = nextBranchSlot(lines);
      w.repos[w.repos.indexOf(line)] = next;
      select(line.id, next.branches.at(-1).id);
      break;
    }
    case "linkBranch": {
      const space = w.repos.find((x) => x.id === p.repo);
      const branch = space?.branches.find((x) => x.id === p.id);
      if (!branch || branch.id === "main") throw Error("请选择有效支线");
      if (!space.branches[0].tasks.some((t) => t.id === p.parentTaskId))
        throw Error("请选择当前故事的任务");
      branch.parentTaskId = p.parentTaskId;
      select(space.id, branch.id);
      break;
    }
    case "saveColumn":
      update(saveColumn(r, p));
      break;
    case "moveColumn":
      update(moveColumn(r, p));
      break;
    case "new": {
      // Resolve both IDs before writing. A moved/closed branch must never fall
      // back to the current board, even when the main lines have similar names.
      const target = p.destination ?? { repoId: r.id, branchId: b.id };
      const line = storyLine(target.repoId);
      const destination = line.branches.find((x) => x.id === target.branchId);
      if (!destination)
        throw Error("支线已变更，请重新选择。");
      const v = parseEntry(p.name, p.today);
      const day = v.day || p.day || (v.due != null ? p.today : "");
      const due = v.due ?? p.due ?? 1439;
      const error = creationError(v, day, due);
      if (error) throw Error(error);
      const t = blank(v.title, day, due);
      t.priority = v.priority ?? p.priority ?? t.priority;
      t.notes = v.notes;
      if (line !== r && p.column != null) includeColumns(r, line, new Set([p.column]));
      const placement = {
        status: p.column ?? 0,
        tasks: taskScope(line, destination).tasks,
      };
      assigned(t, p);
      update(record(line, target.branchId, tagged(t, p.tags), false, placement), line);
      select(line.id, target.branchId);
      break;
    }
    case "edit": {
      const edited = {
        ...task(),
        title: p.name,
        notes: p.notes,
        day: p.day,
        due: p.due,
        priority: p.priority,
      };
      assigned(edited, p);
      update(record(r, owner.id, tagged(edited, p.tags)));
      break;
    }
    case "remove":
      update(record(r, owner.id, task(), true));
      break;
    case "move":
      update(moveCard(r, owner.id, task(), p.status, p.before, scope));
      break;
    case "schedule":
      update(record(r, owner.id, { ...task(), day: p.day, due: p.due }));
      break;
    case "completed":
    case "deleted": {
      const line = storyLine(p.repo ?? r.id);
      const id = p.repo === undefined && p.id === undefined ? b.id : p.id;
      update(closeBranch(line, id, p.action, p.all), line);
      if (line === r && id === b.id) select(r.id);
      break;
    }
    case "changes":
      return JSON.stringify(compare(r.branches[0].tasks, b));
    case "merge":
      update(integrate(r, b, p.choices));
      select(r.id);
      break;
    case "lineDetail":
    case "branchDetail": {
      const view = p.action === "lineDetail" ? lineView(r, w.repos) : branchView(r, b);
      return JSON.stringify({
        timeline: creationGraph(view.timeline),
        events: view.events.reverse().map((e) => ({
          ...e,
          title: storyEventTitle(e),
        })),
      });
    }
    case "timeline":
      return JSON.stringify(creationGraph(r));
    case "history":
      return JSON.stringify(
        [...r.events].reverse().map((e) => ({
          ...e,
          title: storyEventTitle(e),
        })),
      );
    case "repos":
      return JSON.stringify(w.repos);
    case "sync":
      w.sync = p.sync;
      break;
    case "reconcile":
      return JSON.stringify(mergeWorkspace(JSON.parse(p.base), w.repos, JSON.parse(p.remote)));
    case "preview":
      return JSON.stringify(validate(JSON.parse(p.content)));
    case "replace": {
      w.repos = validate(JSON.parse(p.content));
      const line = p.keepSelection && w.repos.find((entry) => entry.id === r.id);
      if (line) {
        select(r.id, line.branches.some((branch) => branch.id === b.id) ? b.id : "main");
      } else {
        select(w.repos[0].id);
      }
      w.sync = p.sync;
      break;
    }
    default:
      throw Error("未知操作");
  }
  return JSON.stringify(w);
}
