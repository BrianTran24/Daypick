'use strict'
const m = require('./model.cjs')
const sync = require('./sync.cjs')
const { DeviceLogin, GitHub, repoName, person } = require('./github.cjs')
const { check, storyID } = m
const view = (s) => ({
  lines: s.lines,
  selected: s.selected,
  theme: s.theme,
  user: s.account?.user,
  repos: s.repos.map(({ pass, ...info }) => info),
  links: s.links.map(({ id, repo, dirty, last }) => ({ id, repo, dirty, last })),
})
class Service {
  constructor(data, save, clientId, transport) {
    this.state = data || m.seed()
    this.save = save
    this.clientId = clientId
    this.transport = transport
    this.queue = Promise.resolve()
  }
  run(type, p = {}) {
    const op = this.queue.then(() => this.perform(type, p))
    this.queue = op.catch(() => {})
    return op
  }
  async perform(type, p) {
    const s = structuredClone(this.state)
    const save = (extra = {}) => {
      m.validate(s.lines)
      this.save(s)
      this.state = s
      return { data: view(s), ...extra }
    }
    const user = s.account?.user
    const github = () => new GitHub(s.account?.token, this.transport)
    const requested = p.repo && repoName(p.repo)
    const connection = s.repos.find((r) => r.name === requested)
    const selected = p.line ?? s.selected
    const l = s.lines.find((l) => l.id === selected)
    check(l, 'The main line doesn’t exist. Choose again.')
    const id = storyID(l)
    const local = s.lines.filter((a) => storyID(a) === id)
    const linked = s.links.find((a) => a.id === id)
    const verify = async (r) => {
      check(r, 'Connect a repository first.')
      const repo = github().repo(r.name)
      const info = await repo.info()
      check(info.id === r.id && r.owner === user.id, 'The repository or account has changed. The operation was stopped.')
      Object.assign(r, info)
      return repo
    }
    const mark = () => {
      if (linked) linked.dirty = true
      return save({ edited: linked?.id })
    }
    switch (type) {
      case 'state':
        return { data: view(s) }
      case 'theme':
        s.theme = s.theme === 'dark' ? 'light' : 'dark'
        return save()
      case 'select':
        check(l)
        s.selected = l.id
        return save()
      case 'newStory':
      case 'newLine': {
        const add = type === 'newLine'
        const name = p.name.trim()
        // '默认主线' is the stored fallback title (Default main line).
        if (add)
          check(!local.some((a) => (a.lineName || '默认主线') === name), 'The main line name already exists.')
        const a = add ? m.line(l.name, id, name) : m.line(name)
        if (add && l.nameChangedAt !== undefined) a.nameChangedAt = l.nameChangedAt
        s.lines.push(a)
        s.selected = a.id
        return add ? mark() : save()
      }
      case 'fork': {
        const branch = m.fork(l, p.name.trim(), user, p.parent)
        return { ...mark(), branch: branch.id }
      }
      case 'edit':
      case 'remove': {
        const b = l.branches.find((b) => b.id === p.branch)
        check(b, 'The branch doesn’t exist.')
        const t = b.tasks.find((t) => t.id === p.task)
        if (p.task) check(t && !b.base?.some((x) => x.id === t.id), 'This task can’t be edited.')
        if (type === 'remove') {
          check(t && p.confirm === true)
          b.tasks.splice(b.tasks.indexOf(t), 1)
          b.taskEdits = { ...b.taskEdits, [t.id]: { removed: Date.now() } }
          l.events.push({
            id: require('node:crypto').randomUUID(),
            branch: b.id,
            title: t.title,
            task: t,
            kind: '删除', // Stored activity kind: Deleted
            ...(user ? { author: { github: user } } : {}),
          })
        } else {
          if (Object.hasOwn(p.patch, 'assignee') || Object.hasOwn(p.patch, 'additionalAssignees')) {
            check(linked)
            const r = s.repos.find((r) => r.name === linked.repo)
            const people = await (await verify(r)).people()
            const chosen = [p.patch.assignee, ...(p.patch.additionalAssignees || [])].filter(Boolean)
            check(
              chosen.every((c) => people.some((u) => u.id === c.id && u.login === c.login)),
              'The collaborators have changed. Choose again.',
            )
            p.patch.assignee = chosen[0] ? person(chosen[0]) : null
            p.patch.additionalAssignees = chosen.length > 1 ? chosen.slice(1).map(person) : null
          }
          if (m.edit(l, b, t, p.patch, user) === t) return { data: view(s) }
        }
        return mark()
      }
      case 'login':
        this.flow = new DeviceLogin(this.clientId, this.transport)
        return this.flow.start()
      case 'cancelLogin':
        this.flow = null
        return {}
      case 'poll': {
        check(this.flow)
        const result = await this.flow.poll()
        if (!result.token) return result
        this.flow = null
        const who = await new GitHub(result.token, this.transport).me()
        check(!user || user.id === who.id, 'The account doesn’t match. Sign out of the original account first.')
        s.account = { token: result.token, user: who }
        return save()
      }
      case 'logout':
        check(p.confirm)
        check(!s.links.some((i) => i.dirty), 'There are unsynced changes. Sync first, or disconnect to keep a local copy.')
        s.lines = s.lines.filter((line) => !s.links.some((k) => k.id === storyID(line)))
        if (!s.lines.length) s.lines = [m.line('My Story')]
        s.repos = []
        s.links = []
        s.account = null
        s.selected = s.lines[0].id
        return save()
      case 'invitations':
        return { items: await github().invitations() }
      case 'answer':
        check(p.confirm)
        await github().answer(p.id, requested, p.accept === true)
        return {}
      case 'create':
        check(p.confirm)
        return { name: await github().create(p.name.trim()) }
      case 'connect': {
        check(!connection, 'This repository is already connected.')
        const repo = github().repo(requested),
          info = await repo.info()
        const cat = await sync.catalog(repo, p.pass)
        if (!cat.head) check(p.pass === p.repeat, 'For an empty repository, enter the same passphrase again.')
        s.repos.push({ ...info, owner: user.id, pass: p.pass, signatures: sync.names(cat.index) })
        return save({ repo: info.name })
      }
      case 'disconnect':
        check(connection && p.confirm)
        s.links = s.links.filter((k) => k.repo !== requested)
        s.repos = s.repos.filter((k) => k.name !== requested)
        return save()
      case 'catalog': {
        const repo = await verify(connection),
          cat = await sync.catalog(repo, connection.pass)
        connection.signatures = sync.names(cat.index)
        return save({
          items: cat.index.stories.map(({ id, name }) => ({ id, name })),
          head: cat.head,
          legacy: !!cat.legacy,
        })
      }
      case 'join':
      case 'publish': {
        check(p.confirm === true)
        const repo = await verify(connection),
          cat = await sync.catalog(repo, connection.pass)
        check(cat.head === p.head, 'The repository has been updated. Choose the story again.')
        const join = type === 'join',
          target = join ? p.id : id
        check(!s.links.some((k) => k.id === target), 'This story is already linked.')
        let lines
        if (join) {
          lines = await sync.readStory(repo, connection.pass, cat, target)
          const match = s.lines.filter((a) => storyID(a) === target)
          if (match.length) check(m.same(match, lines), 'A local story with the same ID differs from the repository version. Both were kept.')
          else {
            check(
              !s.lines.some((a) =>
                lines.some((b) => b.id === a.id || storyID(b) === a.id || b.id === storyID(a)),
              ),
              'Story ID conflict.',
            )
            s.lines.push(...lines)
          }
          s.selected = lines[0].id
        } else {
          check(connection.write && !cat.index.stories.some((a) => a.id === id), 'The repository isn’t writable, or the story ID is duplicated.')
          lines = local
          await sync.write(repo, connection.pass, cat, lines)
        }
        s.links.push({
          id: target,
          repo: requested,
          base: structuredClone(lines),
          dirty: false,
          last: Date.now(),
        })
        connection.signatures = sync.names(cat.index)
        return save()
      }
      case 'sync': {
        check(linked && linked.id === p.story && linked.repo === requested, 'The link has changed. Choose again.')
        const repo = await verify(connection)
        const keep = s.lines.filter((a) => storyID(a) !== id)
        const result = await sync.synchronize(repo, connection.pass, linked, local, connection.write, keep)
        keep.splice(s.lines.indexOf(local[0]), 0, ...result.lines)
        s.lines = keep
        if (!keep.some((a) => a.id === s.selected)) s.selected = result.lines[0].id
        connection.signatures = result.signatures
        Object.assign(linked, { base: structuredClone(result.lines), last: Date.now(), dirty: false })
        return save()
      }
      case 'people': {
        const repo = await verify(connection)
        const people = await repo.people()
        if (await repo.head())
          connection.signatures = sync.names((await sync.catalog(repo, connection.pass)).index)
        return save({ people })
      }
      case 'invite':
        check(p.confirm)
        await (await verify(connection)).invite(p.login.trim(), connection.id)
        return {}
      case 'signature': {
        check(p.confirm)
        const repo = await verify(connection)
        check(connection.write, 'You don’t have write access to the repository.')
        const cat = await sync.catalog(repo, connection.pass)
        check(cat.head, 'Publish a story first.')
        const updated = await sync.write(repo, connection.pass, cat, null, {
          id: user.id,
          name: p.name.trim(),
        })
        connection.signatures = sync.names(updated.index)
        return save()
      }
      case 'import': {
        const lines = m.validate(await sync.open(p.bytes, p.pass))
        const taken = new Set(s.lines.flatMap((a) => [a.id, storyID(a)]))
        check(
          !lines.some((a) => taken.has(a.id) || taken.has(storyID(a))),
          'The backup contains story IDs that already exist on this PC. The import was stopped and nothing was overwritten.',
        )
        s.lines.push(...lines)
        s.selected = lines[0].id
        return save()
      }
      default:
        throw new m.AppError('Unsupported action.')
    }
  }
}
module.exports = { Service, view }
