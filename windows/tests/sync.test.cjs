const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs'),
  path = require('node:path'),
  os = require('node:os')
const { execFileSync } = require('node:child_process')
const { GitHub, DeviceLogin, repoName } = require('../app/github.cjs')
const { Service } = require('../app/service.cjs')
const m = require('../app/model.cjs'),
  s = require('../app/sync.cjs')
const pass = require('node:crypto').randomBytes(24).toString('hex')
const answer = (data, status = 200) => new Response(status === 204 ? null : JSON.stringify(data), { status })
function fixture(t) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'daypick-win-'))
  t.after(() => fs.rmSync(root, { recursive: true, force: true }))
  const env = {
    ...process.env,
    GIT_CONFIG_NOSYSTEM: '1',
    GIT_CONFIG_GLOBAL: os.devNull,
    GIT_AUTHOR_NAME: 'Daypick',
    GIT_COMMITTER_NAME: 'Daypick',
    GIT_AUTHOR_EMAIL: 'sync@daypick.invalid',
    GIT_COMMITTER_EMAIL: 'sync@daypick.invalid',
  }
  const remote = path.join(root, 'remote.git')
  execFileSync('git', ['init', '--bare', '-q', remote], { env })
  function git(args, input) {
    return execFileSync('git', ['--git-dir', remote, ...args], { input, env, maxBuffer: 34000000 })
  }
  const str = (args, stdin) => git(args, stdin).toString().trim()
  const branch = 'refs/heads/daypick-sync'
  const head = () => str(['for-each-ref', '--format=%(objectname)', branch])
  const access = { admin: false, push: true }
  const calls = []
  // A Git Data API double backed by real immutable Git objects and a guarded branch.
  async function transport(url, init) {
    const prefix = 'https://api.github.com/repos/demo/test'
    assert.ok(url.startsWith(prefix))
    assert.equal(init.headers.Authorization, 'Bearer fixture')
    assert.equal(init.redirect, 'error')
    const endpoint = url.slice(prefix.length)
    const body = init.body && JSON.parse(init.body)
    const id = endpoint.split('/').at(-1)
    calls.push([init.method, endpoint])
    if (!endpoint) return answer({ id: 81, full_name: 'demo/test', private: true, permissions: access })
    if (endpoint.startsWith('/collaborators?')) return answer([{ id: 72, login: 'anna', role_name: 'write' }])
    if (endpoint === '/git/ref/heads/daypick-sync')
      return head() ? answer({ ref: branch, object: { type: 'commit', sha: head() } }) : answer({}, 404)
    if (endpoint === '/git/blobs') {
      const bytes = Buffer.from(body.content, 'base64')
      assert.equal(bytes.subarray(0, 4).toString(), 'DPK1')
      for (const word of [pass, 'From Windows', 'Quick Start']) assert.ok(!bytes.includes(word))
      return answer({ sha: str(['hash-object', '-w', '--stdin'], bytes) })
    }
    if (endpoint === '/git/trees') {
      assert.equal(body.tree.length, 1)
      assert.equal(body.tree[0].path, 'daypick.enc')
      return answer({ sha: str(['mktree'], '100644 blob ' + body.tree[0].sha + '\tdaypick.enc\n') })
    }
    if (endpoint === '/git/commits') {
      assert.equal(body.message, 'Encrypted snapshot')
      return answer({
        sha: str(['commit-tree', body.tree, ...body.parents.flatMap((p) => ['-p', p]), '-m', body.message]),
      })
    }
    if (endpoint === '/git/refs' || endpoint === '/git/refs/heads/daypick-sync') {
      if (init.method === 'PATCH') {
        assert.equal(body.force, false)
        git(['merge-base', '--is-ancestor', head(), body.sha])
      } else {
        assert.equal(body.ref, branch)
        assert.equal(head(), '')
      }
      git(['update-ref', branch, body.sha, head() || '0'.repeat(40)])
      return answer({})
    }
    if (endpoint.startsWith('/git/commits/'))
      return answer({ sha: id, tree: { sha: str(['rev-parse', id + '^{tree}']) } })
    if (endpoint.startsWith('/git/trees/')) {
      const sha = str(['rev-parse', id + ':daypick.enc'])
      return answer({
        tree: [
          {
            mode: '100644',
            type: 'blob',
            path: 'daypick.enc',
            sha,
            size: Number(str(['cat-file', '-s', sha])),
          },
        ],
      })
    }
    if (endpoint.startsWith('/git/blobs/'))
      return answer({
        sha: id,
        encoding: 'base64',
        content: git(['cat-file', 'blob', id]).toString('base64'),
      })
    throw Error('unexpected API call ' + endpoint)
  }
  const repo = new GitHub('fixture', transport).repo('demo/test')
  return { root, transport, repo, head, git, access, calls }
}
test('Mac encrypted legacy backup and authentication failure', async () => {
  const files = path.join(__dirname, '../../tests/Fixtures')
  const bytes = Buffer.from(fs.readFileSync(path.join(files, 'legacy-backup.base64'), 'utf8'), 'base64')
  // The legacy fixture was encrypted with this exact passphrase, so it must stay unchanged.
  const rows = await s.open(bytes, '备份测试密钥-e\u0301-daypick')
  assert.deepEqual(
    m.validate(rows),
    JSON.parse(fs.readFileSync(path.join(files, 'legacy-workspace.json'))).repos,
  )
  bytes[50] ^= 1
  await assert.rejects(s.open(bytes, '备份测试密钥-é-daypick'), /damaged/)
  await assert.rejects(s.seal(rows, 'tiny'), /12/)
})
test('OAuth browser flow, polling, cancellation and scope checks', async () => {
  const responses = [
    {
      user_code: 'USER-CODE',
      device_code: 'fixture',
      expires_in: 900,
      interval: 5,
      verification_uri: 'https://github.com/login/device',
    },
    { error: 'slow_down' },
    { access_token: 'fixture', token_type: 'bearer', scope: 'repo' },
  ]
  const d = new DeviceLogin('app', async (url, init) => {
    assert.equal(new URL(url).host, 'github.com')
    return answer(responses.shift())
  })
  assert.deepEqual(await d.start(), { code: 'USER-CODE', wait: 5000 })
  assert.ok((await d.poll()).wait > 0)
  d.next = 0
  assert.equal((await d.poll()).wait, 10000)
  d.next = 0
  await assert.rejects(d.poll(), /permissions/)
  await assert.rejects(d.poll(), /expired/)
  assert.throws(() => repoName('https://attack.invalid/demo/test'))
  assert.equal(repoName('git@github.com:Demo/Test.git'), 'demo/test')
})
test('write one encrypted story, selective read, signature, stale head and unrelated stories', async (t) => {
  const { repo, head } = fixture(t)
  const lines = m.seed().lines,
    other = [m.line('Second Story')]
  const first = await s.write(repo, pass, await s.catalog(repo, pass), lines)
  const next = await s.write(repo, pass, first, other, { id: 72, name: 'Rain' })
  assert.equal(first.index.stories[0].revision, next.index.stories[0].revision)
  assert.deepEqual(await s.readStory(repo, pass, next, lines[0].id), lines)
  await assert.rejects(s.catalog(repo, 'wrong-local-passphrase'), /passphrase/)
  await assert.rejects(s.write(repo, pass, first, lines), /changed/)
  assert.equal(head(), next.head)
  await assert.rejects(s.readStory(repo, pass, next, 'unknown'), /removed/)
  const wrong = structuredClone(next)
  wrong.index.stories[0].revision = next.index.stories[1].revision
  await assert.rejects(s.readStory(repo, pass, wrong, lines[0].id), /match/)
})
test('login secret isolation, publish confirmation, read-only join, assignment, scope and admin gate', async (t) => {
  const { transport, access, head, calls } = fixture(t)
  const acct = { token: 'fixture', user: { id: 72, login: 'anna' } }
  const device = () => new Service({ ...m.seed(), account: acct }, () => {}, 'app', transport)
  const a = device(),
    b = device(),
    repo = 'demo/test'
  const local = a.state.selected
  const publicView = await a.run('connect', { repo, pass, repeat: pass })
  assert.ok(!JSON.stringify(publicView).includes(pass) && !JSON.stringify(publicView).includes('fixture'))
  await assert.rejects(a.run('publish', { repo, head: '' }))
  assert.equal(head(), '')
  await a.run('publish', { repo, head: '', confirm: true })
  await a.run('signature', { repo, name: 'Cloud', confirm: true })
  const old = head()
  await b.run('connect', { repo, pass })
  const cat = await b.run('catalog', { repo })
  await b.run('join', { id: local, repo, head: cat.head, confirm: true })
  assert.equal(head(), old)
  assert.equal(b.state.repos[0].signatures['72'], 'Cloud')
  await assert.rejects(b.run('invite', { repo, login: 'bob', confirm: true }), /admins/)
  assert.ok(!calls.some(([method]) => method === 'PUT'))
  const task = b.state.lines.find((l) => l.id === local).branches[0].tasks[0].id
  await assert.rejects(
    b.run('edit', { branch: 'main', task, patch: { assignee: { id: 99, login: 'fake' } } }),
    /collaborators/,
  )
  await b.run('edit', { branch: 'main', task, patch: { assignee: acct.user } })
  await b.run('newStory', { name: 'Private' })
  const params = { line: local, story: local, repo }
  access.push = false
  await assert.rejects(b.run('sync', params), /write access/)
  assert.equal(head(), old)
  access.push = true
  await b.run('sync', params)
  await a.run('sync', params)
  assert.equal(a.state.lines[0].branches[0].tasks[0].assignee.login, 'anna')
  assert.equal((await a.run('catalog', { repo })).items.length, 1)
  await b.run('logout', { confirm: true })
  assert.equal(b.state.lines.length, 2)
  assert.equal(b.state.account, null)
})
test('same-field and delete/edit conflict preserve both sides', () => {
  const base = m.seed().lines,
    a = structuredClone(base),
    b = structuredClone(base)
  a[0].branches[0].tasks[0].notes = 'left'
  b[0].branches[0].tasks[0].notes = 'right'
  assert.throws(() => m.merge(base, a, b), /kept/)
  a[0].branches[0].tasks.shift()
  assert.throws(() => m.merge(base, a, b), /kept/)
})
test(
  'Mac reads Windows, edits, Windows merges independent fields, Mac verifies',
  { skip: !process.env.DAYPICK_TEST_BRIDGE },
  async (t) => {
    const { root, repo } = fixture(t)
    const base = m.seed().lines,
      l = base[0],
      b = l.branches[0]
    m.edit(
      l,
      b,
      b.tasks[0],
      {
        title: 'From Windows',
        priority: 1,
        assignee: { id: 72, login: 'anna' },
        additionalAssignees: [{ id: 73, login: 'lee' }],
      },
      { id: 72, login: 'anna' },
    )
    base.push(m.line(l.name, l.id, 'Review line'))
    await s.write(repo, pass, await s.catalog(repo, pass), base, { id: 72, name: 'Rain' })
    const bridge = (mode) =>
      execFileSync(process.env.DAYPICK_TEST_BRIDGE, [root, mode], {
        encoding: 'utf8',
        env: { ...process.env, DAYPICK_TEST_PASSPHRASE: pass },
      })
    assert.match(bridge('write'), /Mac published/)
    const mine = structuredClone(base),
      branch = mine[0].branches[0]
    m.edit(mine[0], branch, branch.tasks[0], { priority: 0 }, { id: 72, login: 'anna' })
    const result = await s.synchronize(repo, pass, { id: l.id, base }, mine, true)
    assert.equal(result.lines[0].branches[0].tasks[0].notes, 'Updated on Mac')
    assert.match(bridge('verify'), /Mac verified/)
  },
)

test('invitations bind to the requested repository, recheck admin and leave existing roles alone', async () => {
  const actions = []
  const rights = { push: true }
  const transport = async (url, init) => {
    const path = new URL(url).pathname
    if (init.method !== 'GET') {
      actions.push([init.method, path, init.body])
      return answer(null, 204)
    }
    if (path === '/user/repository_invitations')
      return answer([{ id: 51, repository: { full_name: 'demo/one' }, inviter: { login: 'anna' } }])
    if (path.endsWith('/permission'))
      return answer({ permission: path.includes('/existing/') ? 'read' : 'none' })
    if (path === '/repos/demo/two')
      return answer({ id: 11, full_name: 'demo/two', permissions: rights, private: true })
    throw Error('unexpected')
  }
  const client = new GitHub('fixture', transport),
    repo = client.repo('demo/two')
  await assert.rejects(client.answer(51, 'demo/two', true), /changed/)
  await assert.rejects(repo.invite('lee', 11), /admins/)
  rights.admin = true
  await assert.rejects(repo.invite('lee', 12), /admins/)
  await assert.rejects(repo.invite('existing', 11), /role/)
  assert.deepEqual(actions, [])
  await client.answer(51, 'demo/one', true)
  await client.answer(51, 'demo/one', false)
  await repo.invite('lee', 11)
  assert.deepEqual(actions, [
    ['PATCH', '/user/repository_invitations/51', undefined],
    ['DELETE', '/user/repository_invitations/51', undefined],
    ['PUT', '/repos/demo/two/collaborators/lee', JSON.stringify({ permission: 'push' })],
  ])
})
test('duplicate story/line ids and unsafe column ids block writes', async (t) => {
  const { repo, head, calls } = fixture(t)
  const base = m.seed().lines,
    id = base[0].id
  const invalid = structuredClone(base)
  invalid[0].columns = [0, 1, 2, '"><img>'].map((id) => ({ id, name: String(id) }))
  assert.throws(() => m.validate(invalid))
  const other = m.line('Personal')
  const imported = m.line(base[0].name, id, 'Another main line')
  imported.id = other.id
  const next = await s.write(repo, pass, await s.catalog(repo, pass), [...base, imported])
  const local = structuredClone(base)
  local[0].branches[0].tasks[0].notes = 'changed locally'
  calls.length = 0
  await assert.rejects(s.synchronize(repo, pass, { id, base }, local, true, [other]))
  assert.ok(calls.every(([method]) => method === 'GET'))
  assert.equal(next.head, head())
})
test('failed local persistence preserves previous state and unknown fields', async () => {
  const seed = m.seed()
  seed.lines[0].opaque = { custom: 'extension' }
  const svc = new Service(seed, () => {
    throw Error('Save failed')
  })
  const initial = structuredClone(seed)
  await assert.rejects(
    svc.run('edit', { branch: 'main', task: seed.lines[0].branches[0].tasks[0].id, patch: { notes: 'new' } }),
    /Save failed/,
  )
  assert.deepEqual(svc.state, initial)
})

test('private history uses the signed-in handle, never a repository alias, and omits authors after logout', async () => {
  const user = { id: 72, login: 'anna' }
  const state = m.seed()
  state.lines[0].events[0].author = { localName: 'Historical signature' }
  state.account = { user, token: 'fixture' }
  state.repos.push({ name: 'demo/test', signatures: { 72: 'Repository signature' } })
  const svc = new Service(state, () => {})
  const events = () => svc.state.lines[0].events
  const branch = 'main'
  await svc.run('edit', { branch, patch: { title: 'Private task', day: m.day() } })
  const task = events().at(-1).task.id
  assert.deepEqual(events().at(-1).author, { github: user })
  await svc.run('fork', { name: 'Private branch' })
  assert.deepEqual(events().at(-1).author, { github: user })
  await svc.run('remove', { task, branch, confirm: true })
  assert.deepEqual(events().at(-1).author, { github: user })
  const history = structuredClone(events())
  await svc.run('logout', { confirm: true })
  await svc.run('edit', { branch, patch: { title: 'Offline task', day: m.day() } })
  assert.equal(Object.hasOwn(events().at(-1), 'author'), false)
  assert.deepEqual(events().slice(0, -1), history)
  assert.equal(events()[0].author.localName, 'Historical signature')
  assert.equal(svc.state.links.length, 0)
})
