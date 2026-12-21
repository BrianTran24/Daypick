const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const { JSDOM } = require('jsdom')
const { Service } = require('../app/service.cjs')
const m = require('../app/model.cjs')
const appFile = (name) => fs.readFileSync(path.join(__dirname, '../app', name), 'utf8')
const flush = () => new Promise((done) => setImmediate(done))
async function mount(t, run) {
  const dom = new JSDOM(appFile('index.html'), {
    runScripts: 'outside-only',
    url: 'https://daypick.invalid/',
  })
  const w = dom.window
  t.after(() => w.close())
  const timers = []
  const set = w.setTimeout.bind(w)
  w.setTimeout = (fn, ms, ...args) => (ms === 30000 || ms === 5000 ? timers.push(fn) : set(fn, ms, ...args))
  w.HTMLDialogElement.prototype.showModal = function () {
    this.open = true
  }
  w.HTMLDialogElement.prototype.close = function () {
    this.open = false
  }
  w.structuredClone = structuredClone
  w.daypick = { run: async (type, p) => structuredClone(await run(type, structuredClone(p))) }
  w.eval(appFile('client.js'))
  await flush()
  const $ = (q) => w.document.querySelector(q)
  const click = async (q) => {
    assert.ok($(q), q)
    $(q).click()
    await flush()
  }
  const submit = async () => {
    await click('dialog [type=submit]')
  }
  return { w, $, click, submit, timers }
}
test('create, tag, complete, filter and browse four views with untrusted titles', async (t) => {
  const svc = new Service(null, () => {})
  const { w, $, click, submit } = await mount(t, svc.run.bind(svc))
  assert.ok($('.avatar svg'))
  assert.equal(w.document.querySelectorAll('.card').length, 5)
  await click('.title [data-a=add]')
  $('input[name=title]').value = 'Review <img src=x> & notes'
  $('#tag').value = 'Integration'
  await submit()
  assert.equal($('dialog').open, false)
  assert.equal($('.card b').textContent, 'Review <img src=x> & notes')
  assert.equal($('.card .tag').textContent, 'Integration')
  assert.equal($('.card img'), null)
  await click('.card .checkbox')
  assert.equal(svc.state.lines[0].branches[0].tasks[0].status, 2)
  $('#search').value = 'Review'
  $('#search').dispatchEvent(new w.Event('input', { bubbles: true }))
  assert.equal(w.document.querySelectorAll('.card').length, 1)
  assert.ok($('.card.done'))
  for (const [mode, view] of [
    ['calendar', '.calendar'],
    ['heat', '.heat'],
    ['graph', '.grid'],
    ['board', '.board'],
  ]) {
    await click('nav [data-v=' + mode + ']')
    assert.ok($(view))
  }
  await click('[data-a=stories]')
  await click('[data-a=createStory]')
  $('[name=name]').value = 'Local'
  await submit()
  assert.equal($('.card'), null)
  assert.equal(svc.state.lines.length, 2)
})
test('device sign-in returns no secrets to the page and repository selection requires confirmation', async (t) => {
  const me = { id: 31, login: 'tester' }
  const svc = new Service(
    null,
    () => {},
    'demo',
    async (url) => {
      if (url.endsWith('/device/code'))
        return Response.json({
          user_code: 'TEST-ONLY',
          device_code: 'fixture',
          expires_in: 600,
          interval: 5,
          verification_uri: 'https://github.com/login/device',
        })
      if (url.endsWith('/access_token'))
        return Response.json({ token_type: 'bearer', scope: 'repo,read:org', access_token: 'fixture' })
      if (url.endsWith('/user')) return Response.json(me)
      throw Error('Unexpected URL')
    },
  )
  let opened = false,
    shared = false
  const { click, $, submit, timers } = await mount(t, async (type, p) => {
    if (type === 'openDevice') {
      opened = true
      return {}
    }
    if (type === 'catalog') return { items: [], head: '' }
    if (type === 'publish') {
      assert.equal(p.repo, 'team/one')
      assert.equal(p.confirm, true)
      shared = true
      return {}
    }
    const result = await svc.run(type, p)
    assert.ok(!JSON.stringify(result).includes('fixture'))
    return result
  })
  await click('.avatar')
  await submit()
  assert.equal($('.code').textContent, 'TEST-ONLY')
  assert.ok(opened)
  svc.flow.next = 0
  svc.state.repos.push({ name: 'team/one', id: 2, write: true, private: true, pass: 'fixture' })
  await timers.shift()()
  assert.equal($('.avatar').textContent, 'T')
  await click('dialog [data-a=repos]')
  await click('[data-a=manage]')
  await click('[data-a=choose]')
  assert.equal($('[data-a=join]'), null)
  await click('[data-a=share]')
  assert.equal(shared, false)
  await click('dialog [data-a=close]')
  assert.equal(shared, false)
  await click('aside [data-a=repos]')
  await click('[data-a=manage]')
  await click('[data-a=choose]')
  await click('[data-a=share]')
  await submit()
  assert.equal(shared, true)
})
test('idle sync follows edited story across switches and ignores private edits', async (t) => {
  const state = m.seed(),
    other = m.line('Private Story'),
    ops = []
  const id = state.selected
  state.lines.push(other)
  state.links.push({ id, repo: 'demo/one', dirty: false })
  const svc = new Service(state, () => {})
  const { click, timers, submit, $ } = await mount(t, async (type, p) => {
    if (type === 'sync') {
      ops.push(p)
      return {}
    }
    return svc.run(type, p)
  })
  await click('.card .checkbox')
  await click('[data-a=stories]')
  await click('[data-a=selectStory][data-v="' + other.id + '"]')
  assert.equal(svc.state.selected, other.id)
  await click('.title [data-a=add]')
  $('[name=title]').value = 'Local only'
  await submit()
  assert.equal(svc.state.lines[1].branches[0].tasks[0].title, 'Local only')
  assert.equal(timers.length, 1)
  await timers[0]()
  assert.deepEqual(ops, [{ story: id, line: id, repo: 'demo/one' }])
  assert.equal(svc.state.selected, other.id)
})
