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
const pri = ['高', '中', '低'],
  colors = ['red', 'orange', 'yellow', 'green', 'teal', 'blue', 'purple', 'pink']
const views = { board: '看板', graph: '主支线图', heat: '热力图', calendar: '日历' }
const standard = [
  { id: 0, name: '待处理' },
  { id: 1, name: '进行中' },
  { id: 2, name: '已完成' },
]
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
  await run('sync', { story: target.id, line: l.id, repo: target.repo }, '正在同步「' + l.name + '」…')
  toast('「' + l.name + '」已同步')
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
  cols = [...(current.columns || standard)]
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
    '<div class="caption">主线与支线' +
    ib('newLine', 'add', '新建主线') +
    '</div><div class="tree">' +
    lines
      .map(
        (l) =>
          btn(
            'select',
            '<i class="node"></i><span>' +
              esc(l.lineName || '默认主线') +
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
    btn('fork', icon('add') + '新建支线', 'muted') +
    '</div><div class="bottom">' +
    btn('repos', icon('link') + '<span>' + esc(conn?.name || '关联仓库') + '</span>', 'asideBtn') +
    btn('backupMenu', icon('archive') + '加密备份', 'asideBtn') +
    btn('account', icon('person') + esc(state.user ? '@' + state.user.login : '登录 GitHub'), 'asideBtn') +
    '</div></aside>' +
    '<section class="workspace"><header><nav>' +
    Object.entries(views)
      .map(([k, v]) => btn('view', icon(k) + (k === mode ? v : ''), k === mode ? 'on' : '', k, v))
      .join('') +
    '</nav><div class="space"></div>' +
    ib('theme', 'moon', '切换外观') +
    btn('sync', icon('sync') + (link?.dirty ? '待同步' : '同步'), 'sync', '', '同步当前故事') +
    btn(
      'account',
      state.user ? esc(state.user.login[0].toUpperCase()) : icon('person'),
      'avatar',
      '',
      'GitHub 账号',
    ) +
    '</header>' +
    '<div class="title"><div><p>' +
    esc(current.name) +
    ' &nbsp; / &nbsp; ' +
    (link ? '共享' : '本机') +
    '</p><h1>' +
    esc(
      branch === 'main' ? current.lineName || '默认主线' : current.branches.find((b) => b.id === branch).name,
    ) +
    '<small>' +
    done +
    ' / ' +
    items.length +
    ' 已完成</small></h1></div>' +
    '<div class="space"></div><div class="search">' +
    icon('search') +
    '<input id="search" placeholder="搜索任务" value="' +
    esc(query) +
    '"></div>' +
    '<select id="priority">' +
    opt('all', '全部优先级', filter) +
    [2, 1, 0].map((i) => opt(i, pri[i] + '优先级', filter)).join('') +
    '</select>' +
    btn('add', icon('add') + '新建任务', 'primary', '0') +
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
    btn('done', done ? icon('check') : '', 'checkbox', i, '更改完成状态') +
    '<b>' +
    esc(t.title) +
    '</b><span class="flag p' +
    t.priority +
    '" title="' +
    pri[t.priority] +
    '优先级">' +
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
        ? (t.day === today() ? '今天' : t.day.slice(5).replace('-', '/')) + ' ' + time(t.due)
        : '无截止日期',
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
            ib('add', 'add', '添加任务', c.id) +
            '</div><div class="cards">' +
            cards.map(card).join('') +
            btn('add', icon('add') + '添加任务', 'plus', c.id) +
            '</div></div>'
          )
        })
        .join('') +
      '</div>'
  if (mode === 'calendar') {
    const d = new Date(month.getFullYear(), month.getMonth(), 1)
    const title = d.getFullYear() + ' 年 ' + (d.getMonth() + 1) + ' 月'
    d.setDate(1 - ((d.getDay() + 6) % 7))
    html =
      '<div class="surface"><h2>' +
      title +
      '<div class="space"></div>' +
      ib('prev', 'back', '上个月') +
      btn('now', '今天') +
      ib('next', 'next', '下个月') +
      '</h2><div class="calendar">' +
      [...'一二三四五六日'].map((w) => '<strong>周' + w + '</strong>').join('') +
      Array.from({ length: 42 }, () => {
        const key = dateKey(d),
          cell =
            '<div class="date ' +
            (key === today() ? 'today ' : '') +
            (d.getMonth() === month.getMonth() ? '' : 'off') +
            '">' +
            btn('date', String(d.getDate()), '', key, '当天添加任务') +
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
      '<div class="surface timeline"><h2>主支线时间轴</h2><div class="grid" style="grid-template-columns:150px repeat(' +
      Math.max(1, dates.length) +
      ',168px)"><b>支线</b>' +
      dates.map((d) => '<b>' + esc(d) + '</b>').join('') +
      current.branches
        .filter((b) => branch === 'main' || b.id === branch)
        .map(
          (b) =>
            '<strong>' +
            esc(b.id === 'main' ? current.lineName || '默认主线' : b.name) +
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
                        esc((x.t.day === d ? '截止 · ' : '创建 · ') + x.t.title),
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
        k + ' · ' + count + ' 项',
      )
      d.setDate(d.getDate() + 1)
    }
    html =
      '<div class="surface"><h2>近 52 周 · 任务截止分布</h2><div class="heat">' +
      cells +
      '</div><h2>' +
      focusDate +
      '</h2><div class="results">' +
      (a
        .filter((x) => x.t.day === focusDate)
        .map(card)
        .join('') || btn('date', '当天添加任务', 'plus', focusDate)) +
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
    ib('close', 'close', '关闭') +
    '</h2><section>' +
    html +
    '</section>' +
    (submit
      ? '<div class="foot">' +
        btn('close', '取消', 'soft') +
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
  popup(title, field('名称', 'name', '', 'text', 'required maxlength="100"'), '创建', async (f) => {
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
        .join('') || '暂无协作者'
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
    t ? '任务详情' : '新建任务',
    field(
      '任务名称',
      'title',
      t?.title || '',
      'text',
      'required maxlength="500" placeholder="要完成什么？"',
    ) +
      '<div class="pair">' +
      select(
        '所在支线',
        'branch',
        current.branches
          .filter((a) => !t || a === b)
          .map((a) => opt(a.id, a.id === 'main' ? '主线' : a.name, b.id))
          .join(''),
      ) +
      select('状态', 'status', cols.map((c) => opt(c.id, c.name, t?.status ?? status)).join('')) +
      '</div><div class="pair">' +
      field('截止日期', 'day', t?.day ?? day, 'date', t && !t.day ? '' : 'required') +
      field('时间', 'due', time(t?.due ?? 1439), 'time', 'required') +
      select('优先级', 'priority', [2, 1, 0].map((v) => opt(v, pri[v], t?.priority ?? 1)).join('')) +
      '</div>' +
      '<label>备注<textarea name="notes" rows="3" placeholder="补充任务信息">' +
      esc(t?.notes) +
      '</textarea></label>' +
      '<div class="pair"><b>负责人</b>' +
      btn('choose', link ? '选择协作者' : '关联仓库', 'soft') +
      '</div><div id="assignees">' +
      assigned.map((u) => esc(who(u))).join('、') +
      '</div>' +
      '<div id="taglist"></div><div class="pair"><input id="tag" maxlength="36" placeholder="标签名称" list="labels"><datalist id="labels">' +
      presets.map((v) => opt(v.name, v.name)).join('') +
      '</datalist>' +
      '<select id="color">' +
      colors
        .map((v, j) => opt(v, ['红色', '橙色', '黄色', '绿色', '青色', '蓝色', '紫色', '粉色'][j]))
        .join('') +
      '</select>' +
      ib('tag', 'add', '添加标签') +
      '</div>' +
      (t
        ? '<div class="pair">' +
          (b.id === 'main' ? btn('child', '从任务新建支线', 'muted') : '') +
          btn('remove', '删除任务', 'danger') +
          '</div>'
        : ''),
    t ? '保存修改' : '创建任务',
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
        changed ? '正在验证负责人…' : '',
      )
      closePanel()
    },
    {
      choose: async () => {
        if (!link) {
          toast('请先保存任务，再从左下角关联仓库。')
          return
        }
        const result = await run('people', { repo: link.repo }, '加载协作者…')
        people(result.people)
      },
      untag: (v) => {
        tags.splice(+v, 1)
        taglist()
      },
      tag: addTag,
      child: () => namesForm('fork', '从任务新建支线', t.id),
      remove: () =>
        confirmAction(
          '删除任务',
          '确认删除「' + t.title + '」？' + (link ? '同步后会影响其他协作者。' : ''),
          '确认删除',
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
    '登录 GitHub',
    '<p>通过系统浏览器登录。Daypick 将申请仓库读写和读取组织信息的权限，用于加密同步、邀请和任务指派。</p><p>登录不会上传本机故事。</p>',
    '继续授权',
    async () => {
      const result = await run('login', {}, '获取登录代码…')
      const generation = ++loginID
      inLogin = true
      popup(
        '在 GitHub 上确认登录',
        '<p>在浏览器中输入下方代码。请勿把代码发送给他人。</p><div class="code">' +
          esc(result.code) +
          '</div>' +
          row('open', '打开 GitHub 授权页', 'github.com/login/device') +
          '<p>正在等待授权…</p>',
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
            toast('已登录 GitHub')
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
  const { items } = await run('invitations', {}, '读取邀请…')
  popup(
    '收到的邀请',
    items.map((i, n) => row('offer', i.repo, '来自 @' + i.from, n)).join('') || '<p>暂无仓库邀请</p>',
    null,
    null,
    {
      offer: (n) => {
        const offer = items[n]
        popup(
          offer.repo,
          '<p>来自 @' +
            esc(offer.from) +
            ' 的邀请。接受后仍需输入仓库口令并选择要加入的故事。</p>' +
            btn('reject', '拒绝邀请', 'danger'),
          '接受邀请',
          async () => {
            await run('answer', { ...offer, accept: true, confirm: true }, '接受邀请…')
            if (state.repos.some((r) => r.name === offer.repo)) await chooseStory(offer.repo)
            else connect(offer.repo)
          },
          {
            reject: () =>
              confirmAction('拒绝邀请', offer.repo, '确认拒绝', () =>
                run('answer', { ...offer, accept: false, confirm: true }, '处理中…'),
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
    row('invites', '收到的邀请') +
      row('repos', '全部仓库', state.repos.length + ' 个已连接') +
      row('renew', '重新验证 GitHub') +
      btn('logout', '退出账号', 'danger'),
    null,
    null,
    {
      invites: invitations,
      renew: login,
      logout: () =>
        confirmAction(
          '退出 GitHub',
          '确认移除当前登录、仓库口令和本机共享故事？本机私人故事和 GitHub 仓库会保留。',
          '退出账号',
          () => run('logout', { confirm: true }),
        ),
    },
  )
}
function repos() {
  if (!state.user) return login()
  popup(
    '关联仓库',
    state.repos.map((r) => row('manage', r.name, r.write ? '已连接' : '已连接 · 只读', r.name)).join('') +
      row('connect', '连接其他仓库', '输入仓库地址和工作区加密口令', '', 'link') +
      row('create', '新建私人仓库', '在你的 GitHub 账号下创建', '', 'add') +
      row('invites', '收到的邀请'),
    null,
    null,
    {
      manage,
      connect: () => connect(),
      invites: invitations,
      create: () =>
        popup(
          '新建私人仓库',
          field('仓库名称', 'name', 'daypick-data', 'text', 'required') +
            '<p>将创建带 README 的私人仓库。不会上传任何故事。</p>',
          '确认创建',
          async (f) => {
            const r = await run('create', { name: f.get('name'), confirm: true }, '创建仓库…')
            connect(r.name)
          },
        ),
    },
  )
}
function connect(repo = '') {
  popup(
    '连接 GitHub 仓库',
    field('所有者 / 仓库名', 'repo', repo, 'text', 'required placeholder="owner/repository"') +
      field('工作区加密口令', 'pass', '', 'password', 'required minlength="12" autocomplete="off"') +
      field('首次设置时再输入一次', 'repeat', '', 'password', 'autocomplete="off"') +
      '<p>已同步的仓库请使用 Mac 上的同一口令。新仓库请设置至少 12 个字符的独立口令并妥善保管。</p>',
    '连接仓库',
    async (f) => {
      const r = await run('connect', Object.fromEntries(f), '正在验证仓库和口令…')
      manage(r.repo)
    },
  )
}
function manage(name) {
  const r = state.repos.find((r) => r.name === name)
  popup(
    r.name,
    row('choose', '选择故事', '加入已有故事或发布当前故事') +
      row('people', '协作者与我的署名') +
      btn('disconnect', '断开连接', 'danger'),
    null,
    null,
    {
      choose: () => chooseStory(name),
      people: () => team(name),
      disconnect: () =>
        confirmAction(
          '断开连接',
          name + ' 的故事将保留为本机副本，后续修改不再同步。不会删除远端内容。',
          '确认断开',
          () => run('disconnect', { repo: name, confirm: true }),
        ),
    },
  )
}
async function chooseStory(repo) {
  const r = await run('catalog', { repo }, '读取加密故事目录…')
  const connection = state.repos.find((x) => x.name === repo)
  const available = r.items.filter((i) => !state.links.some((k) => k.id === i.id))
  const share = !link && connection.write && !r.legacy && !r.items.some((i) => i.id === sid(current))
  const visibility = connection.private ? '私人仓库' : '公开仓库'
  popup(
    '选择故事',
    '<p>' +
      esc(repo) +
      ' · ' +
      visibility +
      '</p>' +
      (available.length
        ? available.map((i) => row('join', i.name, '加入故事 · ' + i.id.slice(0, 8), i.id)).join('')
        : '<p>暂无可加入的故事</p>') +
      (share
        ? row(
            'share',
            '发布「' + current.name + '」',
            '将该故事的全部主线、支线、任务及历史加密共享',
            '',
            'link',
          )
        : '') +
      (r.legacy ? '<p>旧格式仅支持读取，请先在 Mac 上升级快照。</p>' : ''),
    null,
    null,
    {
      join: (id) =>
        confirmAction(
          '加入故事',
          '从 ' + repo + ' 加入「' + available.find((i) => i.id === id).name + '」？不会上传其他故事。',
          '确认加入',
          async () => {
            branch = 'main'
            query = ''
            filter = 'all'
            await run('join', { repo, id, head: r.head, confirm: true }, '解密并加入…')
            toast('故事已加入')
          },
        ),
      share: () =>
        confirmAction(
          '确认共享',
          '将「' +
            current.name +
            '」的全部主线、支线、任务和历史记录加密发布到' +
            visibility +
            ' ' +
            repo +
            '。有口令和仓库权限的成员可以读取。',
          '确认发布',
          async () => {
            await run('publish', { line: current.id, repo, head: r.head, confirm: true }, '正在发布…')
            toast('已发布当前故事')
          },
        ),
    },
  )
}
async function team(repo) {
  const r = await run('people', { repo }, '正在读取协作者…'),
    c = state.repos.find((x) => x.name === repo)
  popup(
    '协作者',
    '<p>' +
      esc(repo) +
      '</p>' +
      (c.write
        ? field(
            '我的署名 · 保存后在仓库内共享',
            'name',
            c.signatures?.[state.user.id] || '',
            'text',
            'maxlength="40" required',
          )
        : '') +
      '<h3>成员 · ' +
      r.people.length +
      '</h3>' +
      r.people
        .map((u) => '<div class="member">' + esc(who(u, c)) + '<small>' + esc(u.role) + '</small></div>')
        .join('') +
      (c.write && c.admin ? btn('invite', icon('add') + '邀请协作者', 'soft') : ''),
    c.write ? '保存署名' : null,
    async (f) => {
      await run('signature', { repo, name: f.get('name'), confirm: true }, '加密保存署名…')
      closePanel()
      toast('署名已保存')
    },
    {
      invite: () =>
        popup(
          '邀请协作者',
          field('GitHub 用户名', 'login', '', 'text', 'required') +
            '<p>向 ' +
            esc(repo) +
            ' 邀请一名有写入权限的协作者。</p>',
          '核对邀请',
          (f) => {
            const login = f.get('login')
            confirmAction(
              '发送邀请',
              '授予 @' + login + ' 对 ' + repo + ' 的写入权限？',
              '确认发送',
              async () => {
                await run('invite', { repo, login, confirm: true }, '发送邀请…')
                toast('邀请已提交')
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
      type === 'backup' ? '导出加密备份' : '从备份导入',
      field('加密口令', 'pass', '', 'password', 'minlength="12" required') +
        (type === 'backup'
          ? field('确认口令', 'repeat', '', 'password', 'required') + '<p>将导出所有故事，不含账号凭据。</p>'
          : '<p>仅添加本机尚不存在的故事。编号重复时取消整次导入。</p>'),
      '选择文件',
      async (f) => {
        if (type === 'backup' && f.get('pass') !== f.get('repeat')) return toast('两次口令不一致')
        const r = await run(type, { pass: f.get('pass') }, '处理加密备份…')
        if (!r.canceled) {
          closePanel()
          toast('操作完成')
        }
      },
    )
  popup(
    '加密备份',
    row('export', '导出全部故事', '保存为 Daypick .enc 文件') +
      row('load', '导入加密备份', '兼容 Mac 版的本地加密备份'),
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
        '切换故事',
        all
          .map((l) =>
            row(
              'selectStory',
              l.name,
              state.links.some((k) => k.id === sid(l))
                ? '共享 · ' + state.links.find((k) => k.id === sid(l)).repo
                : '本机故事',
              l.id,
            ),
          )
          .join('') +
          row('createStory', '新增本机故事', '', '', 'add') +
          row('repos', '关联仓库', '', '', 'link'),
        null,
        null,
        { selectStory: (v) => changeLine(v), createStory: () => namesForm('newStory', '新增故事') },
      )
      break
    }
    case 'select':
      return changeLine(v)
    case 'branch':
      return changeLine(...JSON.parse(v))
    case 'newLine':
      return namesForm('newLine', '新增主线')
    case 'fork':
      return namesForm('fork', '新建支线')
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
