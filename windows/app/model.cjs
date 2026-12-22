'use strict'
const { randomUUID: uuid } = require('node:crypto')
const { isDeepStrictEqual: same } = require('node:util')
const colors = ['red', 'orange', 'yellow', 'green', 'teal', 'blue', 'purple', 'pink']
const fields = {
  title: ['title'],
  notes: ['notes'],
  priority: ['priority'],
  tags: ['tags'],
  assignee: ['assignee', 'additionalAssignees'],
  deadline: ['day', 'due'],
  position: ['status', 'rank'],
}
// Errors written for the user. Anything else is replaced by a generic message before it reaches the UI.
class AppError extends Error {}
function check(ok, msg = 'The story data is incomplete or in an incompatible format. The operation was stopped.') {
  if (!ok) throw new AppError(msg)
}
const text = (s) => typeof s === 'string' && !!s.trim()
const storyID = (line) => line.spaceId ?? line.id
const unique = (a) => Array.isArray(a) && a.every(text) && new Set(a).size === a.length
const member = (m) =>
  Number.isSafeInteger(m?.id) && m.id > 0 && text(m.login) && /^[a-zA-Z0-9][a-zA-Z0-9_-]{0,99}$/.test(m.login)
const tagsOK = (a) =>
  Array.isArray(a) &&
  a.every((t) => text(t.name) && colors.includes(t.color)) &&
  unique(a.map((t) => t.name.trim().toLowerCase()))
function day(offset = 0) {
  const d = new Date()
  return new Date(Date.UTC(d.getFullYear(), d.getMonth(), d.getDate() + offset)).toISOString().slice(0, 10)
}
function validate(lines) {
  check(Array.isArray(lines) && lines.length && unique(lines.map((l) => l.id)))
  const stories = new Map(),
    titles = new Set(),
    ids = new Set(lines.map(storyID))
  for (const l of lines) {
    const id = storyID(l)
    check(text(id) && text(l.name) && (!stories.has(id) || stories.get(id) === l.name))
    stories.set(id, l.name)
    check(!ids.has(l.id) || id === l.id, 'A main line ID conflicts with another story.')
    // '默认主线' is the stored fallback title (Default main line). The Mac app uses the same value.
    const title = JSON.stringify([id, l.lineName ?? '默认主线'])
    check((l.lineName === undefined || text(l.lineName)) && !titles.has(title), 'The main line name is invalid or duplicated.')
    titles.add(title)
    if (l.columns !== undefined)
      check(
        Array.isArray(l.columns) &&
          l.columns.every(
            (c, i) => Number.isSafeInteger(c.id) && c.id >= 0 && (i >= 3 || c.id === i) && text(c.name),
          ),
      )
    if (l.columnOrder !== undefined)
      check(Array.isArray(l.columnOrder) && l.columnOrder.every(Number.isSafeInteger))
    const statuses = new Set(l.columns?.map((c) => c.id) ?? [0, 1, 2])
    check([0, 1, 2].every((s) => statuses.has(s)) && (!l.columns || statuses.size === l.columns.length))
    function task(t) {
      check(
        text(t.id) &&
          text(t.title) &&
          typeof t.notes === 'string' &&
          Number.isFinite(t.rank) &&
          statuses.has(t.status) &&
          [0, 1, 2].includes(t.priority) &&
          Number.isInteger(t.due) &&
          t.due >= 0 &&
          t.due < 1440,
      )
      check(
        typeof t.day === 'string' &&
          (t.createdAt === undefined || (Number.isSafeInteger(t.createdAt) && t.createdAt > 0)),
      )
      if (t.day !== '')
        check(/^\d{4}-\d{2}-\d{2}$/.test(t.day) && new Date(t.day).toISOString().startsWith(t.day))
      if (t.tags) check(tagsOK(t.tags))
      if (t.assignee || t.additionalAssignees) {
        const people = [t.assignee, ...(t.additionalAssignees || [])]
        check(people.every(member) && new Set(people.map((m) => m.id)).size === people.length)
      }
    }
    check(l.branches[0]?.id === 'main' && Array.isArray(l.history) && Array.isArray(l.events))
    const all = [...l.branches, ...l.history]
    check(
      unique(all.map((b) => b.id)) &&
        all.every(
          (b) =>
            text(b.name) &&
            (b.colorSlot === undefined || (Number.isSafeInteger(b.colorSlot) && b.colorSlot > 0)),
        ) &&
        unique(l.events.map((e) => e.id)),
    )
    for (const b of l.branches)
      for (const a of b.id === 'main' ? [b.tasks] : [b.tasks, b.base]) {
        check(Array.isArray(a) && unique(a.map((t) => t.id)))
        a.forEach(task)
      }
    const branches = new Set(all.map((b) => b.id)),
      seen = new Set()
    for (const e of l.events) {
      check(text(e.title) && text(e.kind) && branches.has(e.branch))
      if (['root', 'fork'].includes(e.kind)) {
        check(!seen.has(e.branch) && (e.kind === 'root' ? e.branch === 'main' : seen.has('main')))
        seen.add(e.branch)
      } else if (!['merge', 'completed', 'deleted'].includes(e.kind)) task(e.task)
      check(seen.has(e.branch))
    }
    check(seen.size === branches.size)
  }
  return lines
}
function line(name, spaceId, lineName) {
  check(text(name))
  const l = {
    id: uuid(),
    name,
    // Stored values shared with the Mac app: the main branch is named '任务' (Tasks) and the root
    // event title starts with '创建故事' (Created story).
    branches: [{ id: 'main', name: '任务', tasks: [] }],
    history: [],
    events: [{ id: uuid(), kind: 'root', branch: 'main', title: '创建故事「' + name + '」' }],
  }
  if (spaceId) {
    check(text(lineName))
    Object.assign(l, { spaceId, lineName })
  }
  return l
}
// Activity kinds and titles are stored in Chinese so the Mac app can read them: 新增 Added, 编辑 Edited,
// 移至<list> Moved to <list>, 删除 Deleted, 创建支线「name」 Created branch.
function event(l, b, kind, t, user) {
  const e = { id: uuid(), branch: b.id, kind, title: t ? t.title : '创建支线「' + b.name + '」' }
  if (t) e.task = structuredClone(t)
  if (user) e.author = { github: { id: user.id, login: user.login } }
  l.events.push(e)
}
function fork(l, name, user, parentTaskId) {
  check(text(name) && !l.branches.some((b) => b.name === name), 'Use a different branch name.')
  const b = {
    id: uuid(),
    name,
    base: [],
    tasks: [],
    parallel: true,
    colorSlot: l.branches.length + l.history.length,
  }
  if (parentTaskId) {
    check(l.branches[0].tasks.some((t) => t.id === parentTaskId))
    b.parentTaskId = parentTaskId
  }
  l.branches.push(b)
  event(l, b, 'fork', null, user)
  return b
}
function edit(l, b, old, patch, user) {
  const now = Date.now(),
    t = old
      ? structuredClone(old)
      : {
          id: uuid(),
          title: '',
          notes: '',
          day: '',
          due: 1439,
          priority: 1,
          status: 0,
          rank: 0,
          createdAt: now,
        }
  if (old)
    check(b.tasks.includes(old) && !b.base?.some((x) => x.id === old.id), 'Edit inherited tasks on the main line they belong to.')
  for (const k of Object.values(fields).flat())
    if (Object.hasOwn(patch, k)) {
      if (patch[k] === null && ['tags', 'assignee', 'additionalAssignees'].includes(k)) delete t[k]
      else t[k] = patch[k]
    }
  check(text(t.title), 'Enter a task title.')
  check(old || t.day, 'Choose a deadline.')
  if (!old || old.status !== t.status)
    t.rank = Math.min(0, ...b.tasks.filter((x) => x.status === t.status).map((x) => x.rank)) - 1
  if (same(old, t)) return old
  const clocks = (b.taskEdits ??= {})
  const changed = old ? { ...(Object.hasOwn(clocks, t.id) ? clocks[t.id] : {}) } : { added: now }
  if (old)
    for (const [k, keys] of Object.entries(fields))
      if (keys.some((f) => !same(old[f], t[f]))) changed[k] = now
  b.taskEdits = { ...clocks, [t.id]: changed }
  if (old) b.tasks[b.tasks.indexOf(old)] = t
  else b.tasks.unshift(t)
  event(
    l,
    b,
    !old
      ? '新增'
      : t.status !== old.status
        ? '移至' +
          (l.columns?.find((c) => c.id === t.status)?.name ?? ['待处理', '进行中', '已完成'][t.status])
        : '编辑',
    t,
    user,
  )
  return t
}
function seed() {
  const l = line('Quick Start'),
    b = fork(l, 'Cross-device collaboration')
  const examples = [
    [
      'Work across Mac and Windows',
      0,
      0,
      0,
      'Teamwork',
      'orange',
      'Sign in to GitHub on both computers, connect the same repository and enter the same workspace passphrase.',
    ],
    ['Add tags to today’s task', 0, 1, 1, 'Practice', 'blue', 'Open the task details to add several colored tags at once.'],
    ['Drag a card to another list', 1, 0, 1, 'Board', 'teal', 'Drag it to Done, or click the circle on the card.'],
    ['Open Daypick', 2, 0, 2, 'Getting started', 'green', 'Select a branch on the left to see only the tasks on that branch.'],
    [
      'Join a team story from GitHub',
      0,
      2,
      1,
      'Teamwork',
      'purple',
      'Sign in at the top right to see repository invitations. Choose Link Repository, then pick the story to join.',
    ],
  ]
  examples.forEach(([title, status, offset, priority, name, color, notes], i) =>
    edit(l, i === 4 ? b : l.branches[0], null, {
      title,
      notes,
      priority,
      status,
      day: day(offset),
      due: [1080, 960, 1020, 540, 720][i],
      tags: [{ name, color }],
    }),
  )
  return { lines: [l], links: [], repos: [], account: null, theme: 'light', selected: l.id }
}

// Keep opaque Mac fields. Resolve only changes with an unambiguous common base.
function merge(base, local, remote) {
  const conflict = () => {
    throw new AppError('Both sides made incompatible changes. Both copies were kept. Export a backup and review the conflicts.')
  }
  function combine(b, l, r, key = 'lines') {
    if (same(l, b) || same(l, r)) return r
    if (same(r, b)) return l
    if (b == null || l == null || r == null) {
      if (b === undefined && [l, r].every((v) => v && typeof v === 'object' && !Array.isArray(v))) b = {}
      else return conflict()
    }
    if (Array.isArray(b)) {
      if (!['lines', 'branches', 'tasks', 'history', 'events', 'columns'].includes(key)) return conflict()
      const maps = [b, l, r].map((a) => new Map(a.map((x) => [x.id, x])))
      return [...new Set([...maps[2].keys(), ...maps[1].keys()])]
        .map((id) => {
          const [old, left, right] = maps.map((m) => m.get(id))
          if (!old && left && right && !same(left, right)) return conflict()
          if (key === 'tasks' && old && left && right) {
            const out = { ...right }
            for (const keys of Object.values(fields)) {
              const diff = (x, y) => keys.some((k) => !same(x[k], y[k]))
              if (!diff(left, old)) continue
              if (diff(right, old) && diff(left, right)) return conflict()
              for (const k of keys)
                if (Object.hasOwn(left, k)) out[k] = left[k]
                else delete out[k]
            }
            return out
          }
          return combine(old, left, right, 'row')
        })
        .filter(Boolean)
    }
    if (typeof b !== 'object' || typeof l !== 'object' || typeof r !== 'object') {
      if (Number.isSafeInteger(l) && Number.isSafeInteger(r) && Object.hasOwn(fields, key))
        return Math.max(l, r)
      return conflict()
    }
    return Object.fromEntries(
      [...new Set([...Object.keys(r), ...Object.keys(l)])]
        .map((k) => [
          k,
          combine(
            Object.hasOwn(b, k) ? b[k] : undefined,
            Object.hasOwn(l, k) ? l[k] : undefined,
            Object.hasOwn(r, k) ? r[k] : undefined,
            k,
          ),
        ])
        .filter(([, v]) => v !== undefined),
    )
  }
  return validate(combine(base, local, remote))
}
module.exports = { AppError, check, member, text, storyID, validate, day, line, fork, edit, seed, merge, colors, same }
