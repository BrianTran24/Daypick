'use strict'
const $ = (s) => document.querySelector(s)
const shell = $('#shell'),
  panel = $('#panel')
const esc = (s) =>
  String(s ?? '').replace(
    /[&<>"']/g,
    (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c],
  )
const paths = {
  board: 'M3 4h18v16H3z M9 4v16 M15 4v16',
  calendar: 'M3 5h18v16H3z M3 10h18 M8 3v4 M16 3v4',
  graph: 'M5 4v16 M5 15Q5 10 12 10T19 4 M16 4h3v3 M16 17h5 M18.5 14.5v5',
  heat: 'M4 4h6v6H4z M14 4h6v6h-6z M4 14h6v6H4z M14 14h6v6h-6z',
  add: 'M12 5v14 M5 12h14',
  close: 'M6 6l12 12 M6 18L18 6',
  check: 'M4 12l5 5L20 6',
  person: 'M4 21a8 8 0 0116 0 M16 7a4 4 0 11-8 0a4 4 0 118 0',
  sync: 'M20 10a8 8 0 00-14-4l-3 4M3 4v6h6 M4 14a8 8 0 0014 4l3-4 M21 20v-6h-6',
  story: 'M4 5a8 8 0 018 1a8 8 0 018-1v14a8 8 0 00-8 1a8 8 0 00-8-1z M12 6v14',
  link: 'M9 15l6-6 M10 7l3-3a5 5 0 017 7l-3 3 M7 10l-3 3a5 5 0 007 7l3-3',
  back: 'M15 5l-7 7 7 7',
  next: 'M9 5l7 7-7 7',
  moon: 'M20 15A9 9 0 019 4a9 9 0 1011 11Z',
  flag: 'M6 21V4q4-3 8 0t7 0v10q-4 3-8 0t-7 0',
  clock: 'M21 12a9 9 0 11-18 0 9 9 0 1118 0 M12 7v5l3 2',
  search: 'M17 10a7 7 0 11-14 0 7 7 0 1114 0 M15 15l6 6',
  dots: 'M4 12h1 M11 12h1 M18 12h1',
  archive: 'M4 8h16v12H4z M3 4h18v4H3z M10 12h4',
}
const icon = (k) => '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="' + paths[k] + '"/></svg>'
const btn = (a, t, cls = '', v = '', tip = '') =>
  '<button type="button" class="' +
  cls +
  '" data-a="' +
  a +
  '" data-v="' +
  esc(v) +
  '" title="' +
  esc(tip) +
  '" aria-label="' +
  esc(tip || t.replace(/<[^>]+>/g, '')) +
  '">' +
  t +
  '</button>'
const ib = (a, k, title, v = '') => btn(a, icon(k), 'icon', v, title)
const row = (a, title, desc = '', v = '', k = 'next') =>
  btn(
    a,
    '<span><strong>' + esc(title) + '</strong><small>' + esc(desc) + '</small></span>' + icon(k),
    'row',
    v,
  )
const field = (label, name, value = '', type = 'text', extra = '') =>
  '<label>' +
  label +
  '<input name="' +
  name +
  '" type="' +
  type +
  '" value="' +
  esc(value) +
  '" ' +
  extra +
  '></label>'
const opt = (id, name, current) =>
  '<option value="' +
  esc(id) +
  '" ' +
  (String(current) === String(id) ? 'selected' : '') +
  '>' +
  esc(name) +
  '</option>'
const select = (title, name, html) =>
  '<label>' + title + '<select name="' + name + '">' + html + '</select></label>'
const sid = (l) => l.spaceId ?? l.id
const dateKey = (d) =>
  [d.getFullYear(), String(d.getMonth() + 1).padStart(2, '0'), String(d.getDate()).padStart(2, '0')].join('-')
const today = () => dateKey(new Date())
const time = (n) => [Math.floor(n / 60), n % 60].map((x) => String(x).padStart(2, '0')).join(':')
const pri = ['High', 'Medium', 'Low'],
  colors = ['red', 'orange', 'yellow', 'green', 'teal', 'blue', 'purple', 'pink']
const views = { board: 'Board', graph: 'Branches', heat: 'Heatmap', calendar: 'Calendar' }
const standard = [
  { id: 0, name: 'To Do' },
  { id: 1, name: 'In Progress' },
  { id: 2, name: 'Done' },
]
// Mac workspaces store the default list names in Chinese. Show them in English unless the list was renamed.
const stored = ['待处理', '进行中', '已完成']
const listName = (c) => (c.nameChangedAt == null && stored[c.id] === c.name ? standard[c.id].name : c.name)
let state,
  current,
  lines,
  branch = 'main',
  link,
  conn,
  cols,
  items,
  mode = 'board',
  query = '',
  filter = 'all',
  month = new Date(),
  focusDate = today()
let busy = 0,
  toastTimer,
  deviceTimer,
  inLogin = false,
  drag,
  timers = new Map()
function hideToast() {
  $('#toast').hidePopover?.()
  $('#toast').hidden = true
}
function toast(t) {
  clearTimeout(toastTimer)
  $('#toast').textContent = t
  $('#toast').hidden = false
  $('#toast').showPopover?.()
  toastTimer = setTimeout(() => hideToast(), 3800)
}
async function run(type, p = {}, msg = '') {
  if (msg) {
    busy++
    document.body.classList.add('busy')
    if (type === 'sync') document.body.classList.add('syncing')
    toast(msg)
  }
  try {
    const result = await window.daypick.run(type, p)
    if (result.error) throw Error(result.error)
    if (result.data) {
      state = result.data
      render()
    }
    if (result.edited) schedule(result.edited)
    if (msg && $('#toast').textContent === msg) hideToast()
    return result
  } finally {
    if (msg && --busy === 0) document.body.classList.remove('busy', 'syncing')
  }
}
function schedule(id) {
  clearTimeout(timers.get(id))
  timers.set(
    id,
    setTimeout(async () => {
      const target = state.links.find((k) => k.id === id && k.dirty)
      if (!target) return
      if (panel.open || busy || locked || drag) {
        schedule(id)
        return
      }
      try {
        await syncStory(target)
      } catch (e) {
        toast(e.message)
      }
    }, 30000),
  )
}
async function syncStory(target) {
  const l = state.lines.find((a) => sid(a) === target.id)
  await run('sync', { story: target.id, line: l.id, repo: target.repo }, 'Syncing “' + l.name + '”…')
  toast('“' + l.name + '” synced')
}
const own = (b) => b.tasks.filter((t) => !b.base?.some((t0) => t0.id === t.id))
const who = (person, repo = conn) => repo?.signatures?.[person.id] || '@' + person.login
const label = (t) =>
  '<span class="tag ' + (colors.includes(t.color) ? t.color : 'blue') + '">' + esc(t.name) + '</span>'
const currentItems = () =>
  items.filter(
    ({ t }) =>
      (filter === 'all' || String(t.priority) === filter) &&
      [t.title, t.notes, ...(t.tags || []).map((k) => k.name), ...(t.assignee ? [who(t.assignee)] : [])]
        .join(' ')
        .toLowerCase()
        .includes(query.toLowerCase()),
  )
function render() {
  current = state.lines.find((a) => a.id === state.selected) || state.lines[0]
  lines = state.lines.filter((a) => sid(a) === sid(current))
  if (!current.branches.some((b) => b.id === branch)) branch = 'main'
  link = state.links.find((k) => k.id === sid(current))
  conn = state.repos.find((r) => r.name === link?.repo)
  cols = (current.columns || standard).map((c) => ({ ...c, name: listName(c) }))
  if (current.columnOrder)
    cols.sort(
      (a, b) =>
        (current.columnOrder.indexOf(a.id) + 1 || 999) - (current.columnOrder.indexOf(b.id) + 1 || 999),
    )
  items = current.branches
    .filter((b) => branch === 'main' || b.id === branch)
    .flatMap((b) => own(b).map((t) => ({ b, t })))
  items.sort((a, b) => a.t.rank - b.t.rank)
  const done = items.filter((x) => x.t.status === 2).length
  document.body.classList.toggle('dark', state.theme === 'dark')
  shell.innerHTML =
    '<aside><div class="brand">' +
    views[mode] +
    '</div>' +
    btn('stories', icon('story') + '<b>' + esc(current.name) + '</b>' + icon('dots'), 'story') +
    '<div class="caption">Main lines and branches' +
    ib('newLine', 'add', 'New main line') +
    '</div><div class="tree">' +
    lines
      .map(
        (l) =>
          btn(
            'select',
            '<i class="node"></i><span>' +
              esc(l.lineName || 'Default main line') +
              '</span><small>' +
              l.branches.flatMap(own).length +
              '</small>',
            'treeRow ' + (l === current && branch === 'main' ? 'on' : ''),
            l.id,
          ) +
          l.branches
            .slice(1)
            .map((b) =>
              btn(
                'branch',
                '<i class="node c' +
                  ((b.colorSlot || 1) % 5) +
                  '"></i><span>' +
                  esc(b.name) +
                  '</span><small>' +
                  own(b).length +
                  '</small>',
                'treeRow child ' + (l === current && branch === b.id ? 'on' : ''),
                JSON.stringify([l.id, b.id]),
              ),
            )
            .join(''),
      )
      .join('') +
    btn('fork', icon('add') + 'New branch', 'muted') +
    '</div><div class="bottom">' +
    btn('repos', icon('link') + '<span>' + esc(conn?.name || 'Link Repository') + '</span>', 'asideBtn') +
    btn('backupMenu', icon('archive') + 'Encrypted Backup', 'asideBtn') +
    btn('account', icon('person') + esc(state.user ? '@' + state.user.login : 'Sign in to GitHub'), 'asideBtn') +
    '</div></aside>' +
    '<section class="workspace"><header><nav>' +
    Object.entries(views)
      .map(([k, v]) => btn('view', icon(k) + (k === mode ? v : ''), k === mode ? 'on' : '', k, v))
      .join('') +
    '</nav><div class="space"></div>' +
    ib('theme', 'moon', 'Toggle appearance') +
    btn('sync', icon('sync') + (link?.dirty ? 'Sync pending' : 'Sync'), 'sync', '', 'Sync current story') +
    btn(
      'account',
      state.user ? esc(state.user.login[0].toUpperCase()) : icon('person'),
      'avatar',
      '',
      'GitHub account',
    ) +
    '</header>' +
    '<div class="title"><div><p>' +
    esc(current.name) +
    ' &nbsp; / &nbsp; ' +
    (link ? 'Shared' : 'Local') +
    '</p><h1>' +
    esc(
      branch === 'main' ? current.lineName || 'Default main line' : current.branches.find((b) => b.id === branch).name,
    ) +
    '<small>' +
    done +
    ' / ' +
    items.length +
    ' done</small></h1></div>' +
    '<div class="space"></div><div class="search">' +
    icon('search') +
    '<input id="search" placeholder="Search tasks" value="' +
    esc(query) +
    '"></div>' +
    '<select id="priority">' +
    opt('all', 'All priorities', filter) +
    [2, 1, 0].map((i) => opt(i, pri[i] + ' priority', filter)).join('') +
    '</select>' +
    btn('add', icon('add') + 'New task', 'primary', '0') +
    '</div><div id="canvas"></div></section>'
  draw()
}
function card(x) {
  const { t, b } = x,
    i = items.indexOf(x),
    done = t.status === 2
  return (
    '<article draggable="true" tabindex="0" data-a="edit" data-v="' +
    i +
    '" class="card ' +
    (done ? 'done' : '') +
    '"><div>' +
    btn('done', done ? icon('check') : '', 'checkbox', i, 'Change completion status') +
    '<b>' +
    esc(t.title) +
    '</b><span class="flag p' +
    t.priority +
    '" title="' +
    pri[t.priority] +
    ' priority">' +
    icon('flag') +
    '</span></div>' +
    (t.notes ? '<p>' + esc(t.notes) + '</p>' : '') +
    '<div class="labels">' +
    (t.tags || []).map(label).join('') +
    (b.id !== 'main' ? '<em>' + icon('graph') + esc(b.name) + '</em>' : '') +
    '</div>' +
    '<footer class="' +
    (!done && t.day && t.day < today() ? 'late' : '') +
    '">' +
    icon('clock') +
    esc(
      t.day
        ? (t.day === today() ? 'Today' : t.day.slice(5).replace('-', '/')) + ' ' + time(t.due)
        : 'No deadline',
    ) +
    '<span class="space"></span>' +
    (t.assignee
      ? '<small>' +
        esc(who(t.assignee)) +
        (t.additionalAssignees?.length ? ' +' + t.additionalAssignees.length : '') +
        '</small>'
      : '') +
    '</footer></article>'
  )
}
function taskBtn(x) {
  return btn(
    'edit',
    '<i class="dot p' + x.t.priority + '"></i>' + esc(x.t.title),
    'taskmini',
    items.indexOf(x),
  )
}
function draw() {
  const a = currentItems()
  let html = ''
  if (mode === 'board')
    html =
      '<div class="board">' +
      cols
        .map((c) => {
          const cards = a.filter((x) => x.t.status === c.id)
          return (
            '<div class="column" data-column="' +
            c.id +
            '"><div class="coltitle"><i class="node status' +
            c.id +
            '"></i>' +
            esc(c.name) +
            '<small>' +
            cards.length +
            '</small><div class="space"></div>' +
            ib('add', 'add', 'Add task', c.id) +
            '</div><div class="cards">' +
            cards.map(card).join('') +
            btn('add', icon('add') + 'Add task', 'plus', c.id) +
            '</div></div>'
          )
        })
        .join('') +
      '</div>'
  if (mode === 'calendar') {
    const d = new Date(month.getFullYear(), month.getMonth(), 1)
    const title = d.toLocaleDateString('en-US', { month: 'long', year: 'numeric' })
    d.setDate(1 - ((d.getDay() + 6) % 7))
    html =
      '<div class="surface"><h2>' +
      title +
      '<div class="space"></div>' +
      ib('prev', 'back', 'Previous month') +
      btn('now', 'Today') +
      ib('next', 'next', 'Next month') +
      '</h2><div class="calendar">' +
      ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'].map((w) => '<strong>' + w + '</strong>').join('') +
      Array.from({ length: 42 }, () => {
        const key = dateKey(d),
          cell =
            '<div class="date ' +
            (key === today() ? 'today ' : '') +
            (d.getMonth() === month.getMonth() ? '' : 'off') +
            '">' +
            btn('date', String(d.getDate()), '', key, 'Add a task for this day') +
            a
              .filter((x) => x.t.day === key)
              .map(taskBtn)
              .join('') +
            '</div>'
        d.setDate(d.getDate() + 1)
        return cell
      }).join('') +
      '</div></div>'
  }
  if (mode === 'graph') {
    const dates = [
      ...new Set(
        a.flatMap((x) => [x.t.createdAt ? dateKey(new Date(x.t.createdAt)) : '', x.t.day]).filter(Boolean),
      ),
    ].sort()
    html =
      '<div class="surface timeline"><h2>Branch timeline</h2><div class="grid" style="grid-template-columns:150px repeat(' +
      Math.max(1, dates.length) +
      ',168px)"><b>Branch</b>' +
      dates.map((d) => '<b>' + esc(d) + '</b>').join('') +
      current.branches
        .filter((b) => branch === 'main' || b.id === branch)
        .map(
          (b) =>
            '<strong>' +
            esc(b.id === 'main' ? current.lineName || 'Default main line' : b.name) +
            '</strong>' +
            dates
              .map((d) => {
                const hit = a.filter(
                  (x) =>
                    x.b === b && (x.t.day === d || (x.t.createdAt && dateKey(new Date(x.t.createdAt)) === d)),
                )
                return (
                  '<div class="track c' +
                  ((b.colorSlot || 0) % 5) +
                  '">' +
                  (hit.length ? '<i></i>' : '') +
                  hit
                    .map((x) =>
                      btn(
                        'edit',
                        esc((x.t.day === d ? 'Due · ' : 'Created · ') + x.t.title),
                        'taskmini',
                        items.indexOf(x),
                      ),
                    )
                    .join('') +
                  '</div>'
                )
              })
              .join(''),
        )
        .join('') +
      '</div></div>'
  }
  if (mode === 'heat') {
    const d = new Date()
    d.setDate(d.getDate() - 363)
    let cells = ''
    for (let i = 0; i < 364; i++) {
      const k = dateKey(d),
        count = a.filter((x) => x.t.day === k).length
      cells += btn(
        'focus',
        '',
        'cell level' + Math.min(count, 4) + (k === focusDate ? ' chosen' : ''),
        k,
        k + ' · ' + count + (count === 1 ? ' task' : ' tasks'),
      )
      d.setDate(d.getDate() + 1)
    }
    html =
      '<div class="surface"><h2>Last 52 weeks · task deadlines</h2><div class="heat">' +
      cells +
      '</div><h2>' +
      focusDate +
      '</h2><div class="results">' +
      (a
        .filter((x) => x.t.day === focusDate)
        .map(card)
        .join('') || btn('date', 'Add a task for this day', 'plus', focusDate)) +
      '</div></div>'
  }
  $('#canvas').innerHTML = html
}

let submitAction,
  actions = {},
  loginID = 0
function closePanel() {
  panel.close()
  submitAction = null
  actions = {}
  if (inLogin) {
    inLogin = false
    loginID++
    clearTimeout(deviceTimer)
    run('cancelLogin').catch(() => {})
  }
}
function popup(title, html, submit, handler, handlers = {}) {
  actions = handlers
  submitAction = handler
  panel.innerHTML =
    '<form><h2>' +
    esc(title) +
    '<span class="space"></span>' +
    ib('close', 'close', 'Close') +
    '</h2><section>' +
    html +
    '</section>' +
    (submit
      ? '<div class="foot">' +
        btn('close', 'Cancel', 'soft') +
        '<button class="primary" type="submit">' +
        esc(submit) +
        '</button></div>'
      : '') +
    '</form>'
  if (!panel.open) panel.showModal()
  panel.querySelector('input:not([type=checkbox]):not([type=hidden])')?.focus()
}
function confirmAction(title, body, action, fn) {
  popup(title, '<p class="notice">' + esc(body) + '</p>', action, async () => {
    await fn()
    closePanel()
  })
}
function namesForm(type, title, parent) {
  popup(title, field('Name', 'name', '', 'text', 'required maxlength="100"'), 'Create', async (f) => {
    const r = await run(type, { name: f.get('name'), parent })
    closePanel()
    branch = r.branch || 'main'
    query = ''
    filter = 'all'
    render()
  })
}
function editor(i, status = 0, day = today()) {
  const x = items[i],
    t = x?.t,
    b = x?.b || current.branches.find((b) => b.id === branch)
  let tags = structuredClone(t?.tags || []),
    assigned = t?.assignee ? [t.assignee, ...(t.additionalAssignees || [])] : [],
    changed = false
  const presets = [
    ...new Map(
      lines
        .flatMap((l) => l.branches.flatMap(own).flatMap((t) => t.tags || []))
        .map((t) => [t.name.toLowerCase(), t]),
    ).values(),
  ]
  const taglist = () =>
    ($('#taglist').innerHTML = tags.map((t, i) => btn('untag', label(t) + ' ×', 'small', i)).join(''))
  function people(list) {
    $('#assignees').innerHTML =
      list
        .map(
          (u) =>
            '<label class="option"><input type="checkbox" value="' +
            u.id +
            '" ' +
            (assigned.some((m) => m.id === u.id) ? 'checked' : '') +
            '>' +
            esc(who(u)) +
            '</label>',
        )
        .join('') || 'No collaborators yet'
    $('#assignees').onchange = () => {
      changed = true
      assigned = list.filter((u) => $('#assignees').querySelector('input[value="' + u.id + '"]').checked)
    }
  }
  function addTag() {
    const name = $('#tag').value.trim()
    if (!name) return
    tags = tags.filter((t) => t.name.toLowerCase() !== name.toLowerCase())
    tags.push({ name, color: $('#color').value })
    $('#tag').value = ''
    taglist()
  }
  popup(
    t ? 'Task details' : 'New task',
    field(
      'Task name',
      'title',
      t?.title || '',
      'text',
      'required maxlength="500" placeholder="What needs to be done?"',
    ) +
      '<div class="pair">' +
      select(
        'Branch',
        'branch',
        current.branches
          .filter((a) => !t || a === b)
          .map((a) => opt(a.id, a.id === 'main' ? 'Main line' : a.name, b.id))
          .join(''),
      ) +
      select('Status', 'status', cols.map((c) => opt(c.id, c.name, t?.status ?? status)).join('')) +
      '</div><div class="pair">' +
      field('Deadline', 'day', t?.day ?? day, 'date', t && !t.day ? '' : 'required') +
      field('Time', 'due', time(t?.due ?? 1439), 'time', 'required') +
      select('Priority', 'priority', [2, 1, 0].map((v) => opt(v, pri[v], t?.priority ?? 1)).join('')) +
      '</div>' +
      '<label>Notes<textarea name="notes" rows="3" placeholder="Add more details">' +
      esc(t?.notes) +
      '</textarea></label>' +
      '<div class="pair"><b>Assignees</b>' +
      btn('choose', link ? 'Choose collaborators' : 'Link Repository', 'soft') +
      '</div><div id="assignees">' +
      assigned.map((u) => esc(who(u))).join('、') +
      '</div>' +
      '<div id="taglist"></div><div class="pair"><input id="tag" maxlength="36" placeholder="Tag name" list="labels"><datalist id="labels">' +
      presets.map((v) => opt(v.name, v.name)).join('') +
      '</datalist>' +
      '<select id="color">' +
      colors
        .map((v, j) => opt(v, ['Red', 'Orange', 'Yellow', 'Green', 'Teal', 'Blue', 'Purple', 'Pink'][j]))
        .join('') +
      '</select>' +
      ib('tag', 'add', 'Add tag') +
      '</div>' +
      (t
        ? '<div class="pair">' +
          (b.id === 'main' ? btn('child', 'New branch from task', 'muted') : '') +
          btn('remove', 'Delete task', 'danger') +
          '</div>'
        : ''),
    t ? 'Save changes' : 'Create task',
    async (f) => {
      addTag()
      const [h, min] = f.get('due').split(':').map(Number)
      const patch = {
        title: f.get('title').trim(),
        notes: f.get('notes'),
        day: f.get('day'),
        due: h * 60 + min,
        status: Number(f.get('status')),
        priority: Number(f.get('priority')),
        tags: tags.length ? tags : null,
      }
      if (changed)
        Object.assign(patch, { assignee: assigned[0] || null, additionalAssignees: assigned.slice(1) })
      await run(
        'edit',
        { line: current.id, branch: f.get('branch'), task: t?.id, patch },
        changed ? 'Verifying assignees…' : '',
      )
      closePanel()
    },
    {
      choose: async () => {
        if (!link) {
          toast('Save the task first, then link a repository from the lower left.')
          return
        }
        const result = await run('people', { repo: link.repo }, 'Loading collaborators…')
        people(result.people)
      },
      untag: (v) => {
        tags.splice(+v, 1)
        taglist()
      },
      tag: addTag,
      child: () => namesForm('fork', 'New branch from task', t.id),
      remove: () =>
        confirmAction(
          'Delete task',
          'Delete “' + t.title + '”?' + (link ? ' Other collaborators will be affected after syncing.' : ''),
          'Delete',
          () => run('remove', { line: current.id, branch: b.id, task: t.id, confirm: true }),
        ),
    },
  )
  taglist()
  $('#tag').onchange = () => {
    const t = presets.find((t) => t.name === $('#tag').value)
    if (t) $('#color').value = t.color
  }
  $('#tag').onkeydown = (e) => {
    if (e.key === 'Enter') {
      e.preventDefault()
      addTag()
    }
  }
}
function login() {
  popup(
    'Sign in to GitHub',
    '<p>Sign in through your system browser. Daypick will request permission to read and write repositories and to read organization information, for encrypted sync, invitations and task assignment.</p><p>Signing in does not upload your local stories.</p>',
    'Continue',
    async () => {
      const result = await run('login', {}, 'Getting a sign-in code…')
      const generation = ++loginID
      inLogin = true
      popup(
        'Confirm sign-in on GitHub',
        '<p>Enter the code below in your browser. Don’t share it with anyone.</p><div class="code">' +
          esc(result.code) +
          '</div>' +
          row('open', 'Open the GitHub authorization page', 'github.com/login/device') +
          '<p>Waiting for authorization…</p>',
        null,
        null,
        { open: () => run('openDevice') },
      )
      const poll = async () => {
        if (generation !== loginID) return
        try {
          const r = await run('poll')
          if (generation !== loginID) return
          if (r.wait) deviceTimer = setTimeout(poll, r.wait)
          else {
            inLogin = false
            account()
            toast('Signed in to GitHub')
          }
        } catch (e) {
          closePanel()
          toast(e.message)
        }
      }
      deviceTimer = setTimeout(poll, result.wait)
      await run('openDevice')
    },
  )
}
async function invitations() {
  const { items } = await run('invitations', {}, 'Loading invitations…')
  popup(
    'Received Invitations',
    items.map((i, n) => row('offer', i.repo, 'From @' + i.from, n)).join('') || '<p>No repository invitations</p>',
    null,
    null,
    {
      offer: (n) => {
        const offer = items[n]
        popup(
          offer.repo,
          '<p>Invitation from @' +
            esc(offer.from) +
            '. After accepting, you still need to enter the repository passphrase and choose a story to join.</p>' +
            btn('reject', 'Decline invitation', 'danger'),
          'Accept invitation',
          async () => {
            await run('answer', { ...offer, accept: true, confirm: true }, 'Accepting invitation…')
            if (state.repos.some((r) => r.name === offer.repo)) await chooseStory(offer.repo)
            else connect(offer.repo)
          },
          {
            reject: () =>
              confirmAction('Decline invitation', offer.repo, 'Decline', () =>
                run('answer', { ...offer, accept: false, confirm: true }, 'Working…'),
              ),
          },
        )
      },
    },
  )
}
function account() {
  if (!state.user) return login()
  popup(
    '@' + state.user.login,
    row('invites', 'Received Invitations') +
      row('repos', 'All repositories', state.repos.length + ' connected') +
      row('renew', 'Re-verify GitHub') +
      btn('logout', 'Sign out', 'danger'),
    null,
    null,
    {
      invites: invitations,
      renew: login,
      logout: () =>
        confirmAction(
          'Sign out of GitHub',
          'Remove the current sign-in, repository passphrases and shared stories on this PC? Your private local stories and GitHub repositories will be kept.',
          'Sign out',
          () => run('logout', { confirm: true }),
        ),
    },
  )
}
function repos() {
  if (!state.user) return login()
  popup(
    'Link Repository',
    state.repos.map((r) => row('manage', r.name, r.write ? 'Connected' : 'Connected · Read-only', r.name)).join('') +
      row('connect', 'Connect another repository', 'Enter the repository address and workspace passphrase', '', 'link') +
      row('create', 'Create private repository', 'Created under your GitHub account', '', 'add') +
      row('invites', 'Received Invitations'),
    null,
    null,
    {
      manage,
      connect: () => connect(),
      invites: invitations,
      create: () =>
        popup(
          'Create private repository',
          field('Repository name', 'name', 'daypick-data', 'text', 'required') +
            '<p>This creates a private repository with a README. No stories will be uploaded.</p>',
          'Create',
          async (f) => {
            const r = await run('create', { name: f.get('name'), confirm: true }, 'Creating repository…')
            connect(r.name)
          },
        ),
    },
  )
}
function connect(repo = '') {
  popup(
    'Connect GitHub Repository',
    field('Owner / repository', 'repo', repo, 'text', 'required placeholder="owner/repository"') +
      field('Workspace passphrase', 'pass', '', 'password', 'required minlength="12" autocomplete="off"') +
      field('Enter again when setting up for the first time', 'repeat', '', 'password', 'autocomplete="off"') +
      '<p>For a repository that is already synced, use the same passphrase as on your Mac. For a new repository, set a separate passphrase of at least 12 characters and keep it safe.</p>',
    'Connect',
    async (f) => {
      const r = await run('connect', Object.fromEntries(f), 'Verifying repository and passphrase…')
      manage(r.repo)
    },
  )
}
function manage(name) {
  const r = state.repos.find((r) => r.name === name)
  popup(
    r.name,
    row('choose', 'Choose Story', 'Join an existing story or publish the current one') +
      row('people', 'Collaborators and My Signature') +
      btn('disconnect', 'Disconnect', 'danger'),
    null,
    null,
    {
      choose: () => chooseStory(name),
      people: () => team(name),
      disconnect: () =>
        confirmAction(
          'Disconnect',
          'Stories from ' + name + ' will be kept as local copies. Later changes will no longer sync, and nothing is deleted from the remote.',
          'Disconnect',
          () => run('disconnect', { repo: name, confirm: true }),
        ),
    },
  )
}
async function chooseStory(repo) {
  const r = await run('catalog', { repo }, 'Reading the encrypted story catalog…')
  const connection = state.repos.find((x) => x.name === repo)
  const available = r.items.filter((i) => !state.links.some((k) => k.id === i.id))
  const share = !link && connection.write && !r.legacy && !r.items.some((i) => i.id === sid(current))
  const visibility = connection.private ? 'private repository' : 'public repository'
  popup(
    'Choose Story',
    '<p>' +
      esc(repo) +
      ' · ' +
      visibility +
      '</p>' +
      (available.length
        ? available.map((i) => row('join', i.name, 'Join story · ' + i.id.slice(0, 8), i.id)).join('')
        : '<p>No stories available to join</p>') +
      (share
        ? row(
            'share',
            'Publish “' + current.name + '”',
            'Share all main lines, branches, tasks and history of this story, encrypted',
            '',
            'link',
          )
        : '') +
      (r.legacy ? '<p>The legacy format is read-only. Upgrade the snapshot on your Mac first.</p>' : ''),
    null,
    null,
    {
      join: (id) =>
        confirmAction(
          'Join Story',
          'Join “' + available.find((i) => i.id === id).name + '” from ' + repo + '? No other stories will be uploaded.',
          'Join',
          async () => {
            branch = 'main'
            query = ''
            filter = 'all'
            await run('join', { repo, id, head: r.head, confirm: true }, 'Decrypting and joining…')
            toast('Story joined')
          },
        ),
      share: () =>
        confirmAction(
          'Confirm Sharing',
          'Publish all main lines, branches, tasks and history of “' +
            current.name +
            '”, encrypted, to the ' +
            visibility +
            ' ' +
            repo +
            '. Members with the passphrase and repository access can read it.',
          'Publish',
          async () => {
            await run('publish', { line: current.id, repo, head: r.head, confirm: true }, 'Publishing…')
            toast('Current story published')
          },
        ),
    },
  )
}
async function team(repo) {
  const r = await run('people', { repo }, 'Loading collaborators…'),
    c = state.repos.find((x) => x.name === repo)
  popup(
    'Collaborators',
    '<p>' +
      esc(repo) +
      '</p>' +
      (c.write
        ? field(
            'My signature · shared in the repository once saved',
            'name',
            c.signatures?.[state.user.id] || '',
            'text',
            'maxlength="40" required',
          )
        : '') +
      '<h3>Members · ' +
      r.people.length +
      '</h3>' +
      r.people
        .map((u) => '<div class="member">' + esc(who(u, c)) + '<small>' + esc(u.role) + '</small></div>')
        .join('') +
      (c.write && c.admin ? btn('invite', icon('add') + 'Invite collaborator', 'soft') : ''),
    c.write ? 'Save signature' : null,
    async (f) => {
      await run('signature', { repo, name: f.get('name'), confirm: true }, 'Saving signature, encrypted…')
      closePanel()
      toast('Signature saved')
    },
    {
      invite: () =>
        popup(
          'Invite collaborator',
          field('GitHub username', 'login', '', 'text', 'required') +
            '<p>Invite a collaborator with write access to ' +
            esc(repo) +
            '.</p>',
          'Review invitation',
          (f) => {
            const login = f.get('login')
            confirmAction(
              'Send Invitation',
              'Grant @' + login + ' write access to ' + repo + '?',
              'Send',
              async () => {
                await run('invite', { repo, login, confirm: true }, 'Sending invitation…')
                toast('Invitation sent')
              },
            )
          },
        ),
    },
  )
}
function backupMenu() {
  const backup = (type) =>
    popup(
      type === 'backup' ? 'Export Encrypted Backup' : 'Import from Backup',
      field('Passphrase', 'pass', '', 'password', 'minlength="12" required') +
        (type === 'backup'
          ? field('Confirm passphrase', 'repeat', '', 'password', 'required') + '<p>All stories will be exported, without account credentials.</p>'
          : '<p>Only stories that don’t exist on this PC will be added. If any ID is duplicated, the whole import is canceled.</p>'),
      'Choose File',
      async (f) => {
        if (type === 'backup' && f.get('pass') !== f.get('repeat')) return toast('The passphrases don’t match')
        const r = await run(type, { pass: f.get('pass') }, 'Processing the encrypted backup…')
        if (!r.canceled) {
          closePanel()
          toast('Done')
        }
      },
    )
  popup(
    'Encrypted Backup',
    row('export', 'Export all stories', 'Save as a Daypick .enc file') +
      row('load', 'Import encrypted backup', 'Compatible with local encrypted backups from the Mac app'),
    null,
    null,
    { export: () => backup('backup'), load: () => backup('import') },
  )
}

async function changeLine(id, b = 'main') {
  branch = b
  query = ''
  filter = 'all'
  await run('select', { line: id })
  closePanel()
}
function dispatch(a, v) {
  if (a === 'close') return closePanel()
  if (panel.open && Object.hasOwn(actions, a)) return actions[a](v)
  switch (a) {
    case 'account':
      return account()
    case 'backupMenu':
      return backupMenu()
    case 'repos':
      return repos()
    case 'sync':
      return link ? syncStory(link) : repos()
    case 'stories': {
      const all = [...new Map(state.lines.map((l) => [sid(l), l])).values()]
      popup(
        'Switch Story',
        all
          .map((l) =>
            row(
              'selectStory',
              l.name,
              state.links.some((k) => k.id === sid(l))
                ? 'Shared · ' + state.links.find((k) => k.id === sid(l)).repo
                : 'Local story',
              l.id,
            ),
          )
          .join('') +
          row('createStory', 'New local story', '', '', 'add') +
          row('repos', 'Link Repository', '', '', 'link'),
        null,
        null,
        { selectStory: (v) => changeLine(v), createStory: () => namesForm('newStory', 'New Story') },
      )
      break
    }
    case 'select':
      return changeLine(v)
    case 'branch':
      return changeLine(...JSON.parse(v))
    case 'newLine':
      return namesForm('newLine', 'New Main Line')
    case 'fork':
      return namesForm('fork', 'New Branch')
    case 'theme':
      return run('theme')
    case 'view':
      mode = v
      render()
      break
    case 'prev':
    case 'next':
      month = new Date(month.getFullYear(), month.getMonth() + (a === 'next' ? 1 : -1), 1)
      draw()
      break
    case 'now':
      month = new Date()
      draw()
      break
    case 'date':
      return editor(-1, 0, v)
    case 'focus':
      focusDate = v
      draw()
      break
    case 'edit':
      return editor(+v)
    case 'add':
      return editor(-1, +v)
    case 'done':
      return move(+v, items[v].t.status === 2 ? 0 : 2)
  }
}
function move(i, status) {
  const { t, b } = items[i]
  return run('edit', { line: current.id, branch: b.id, task: t.id, patch: { status } })
}
let locked = false
async function act(fn) {
  if (locked || busy) return
  locked = true
  try {
    await fn()
  } catch (e) {
    toast(e.message)
  } finally {
    locked = false
  }
}
panel.oncancel = (e) => {
  e.preventDefault()
  if (!busy && !locked) closePanel()
}
panel.onsubmit = (e) => {
  e.preventDefault()
  const form = new FormData(e.target)
  if (submitAction) act(() => submitAction(form))
}
document.onclick = (e) => {
  const el = e.target.closest('[data-a]')
  if (el) act(() => dispatch(el.dataset.a, el.dataset.v))
}
document.onkeydown = (e) => {
  if (panel.open || busy || locked) return
  if (e.ctrlKey && e.key.toLowerCase() === 'n') {
    e.preventDefault()
    editor(-1)
  }
  if (e.ctrlKey && e.key.toLowerCase() === 'f') {
    e.preventDefault()
    $('#search')?.focus()
  }
  if (e.key === 'Enter' && e.target.matches('article')) editor(+e.target.dataset.v)
}
shell.oninput = (e) => {
  if (e.target.id === 'search') {
    query = e.target.value
    draw()
  }
}
shell.onchange = (e) => {
  if (e.target.id === 'priority') {
    filter = e.target.value
    draw()
  }
}
shell.ondragstart = (e) => {
  const el = e.target.closest('article')
  if (!el || busy) return e.preventDefault()
  drag = { i: +el.dataset.v }
  e.dataTransfer.setData('text/plain', 'Daypick')
  e.dataTransfer.effectAllowed = 'move'
}
function clearDrag() {
  drag = null
  document.querySelectorAll('.over').forEach((el) => el.classList.remove('over'))
}
shell.ondragend = clearDrag
shell.ondragover = (e) => {
  const col = e.target.closest('.column')
  if (!drag || !col) return
  e.preventDefault()
  document.querySelectorAll('.over').forEach((el) => el.classList.remove('over'))
  col.classList.add('over')
}
shell.ondrop = (e) => {
  e.preventDefault()
  const col = e.target.closest('.column'),
    x = drag
  clearDrag()
  if (x && col) act(() => move(x.i, +col.dataset.column))
}
run('state')
  .then(() => state.links.filter((l) => l.dirty).forEach((l) => schedule(l.id)))
  .catch((e) => toast(e.message))
