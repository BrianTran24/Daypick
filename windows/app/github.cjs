'use strict'
const { check, member } = require('./model.cjs')
const api = 'https://api.github.com'
const sha = (s) => typeof s === 'string' && /^[0-9a-f]{40}$/.test(s)
function repoName(input) {
  const name = String(input)
    .trim()
    .replace(/^(https:\/\/github\.com\/|git@github\.com:)/i, '')
    .replace(/\/$/, '')
    .replace(/\.git$/i, '')
  check(
    /^[a-z0-9][a-z0-9-]{0,38}\/[a-z0-9_.-]{1,100}$/i.test(name) && !['.', '..'].includes(name.split('/')[1]),
    '请输入 GitHub 的所有者/仓库名。',
  )
  return name.toLowerCase()
}
const person = (u) => {
  check(member(u), 'GitHub 账号无效。')
  return { id: u.id, login: u.login }
}
async function request(url, init, missing = false, transport = fetch) {
  let res
  try {
    res = await transport(url, { ...init, redirect: 'error', signal: AbortSignal.timeout(45000) })
  } catch {
    throw Error('无法连接 GitHub，请检查网络和仓库地址，稍后重试。')
  }
  if (res.status === 404 && missing) return null
  if (!res.ok)
    throw Error(
      {
        401: 'GitHub 登录已失效，请重新登录。',
        403: 'GitHub 拒绝访问，请检查权限、组织授权或请求限额。',
        404: '找不到仓库或没有读取权限。',
        409: '仓库尚未初始化或已变更。空仓库请先添加 README。',
        422: '仓库已更新或操作不可用，请刷新后重试。',
        429: 'GitHub 请求过多，请稍后重试。',
      }[res.status] || 'GitHub 请求失败（HTTP ' + res.status + '）。',
    )
  if (res.status === 204) return null
  return res.json()
}
class DeviceLogin {
  constructor(client, transport) {
    this.client = client
    this.transport = transport
  }
  post(path, fields) {
    return request(
      'https://github.com/login/' + path,
      {
        method: 'POST',
        headers: { Accept: 'application/json' },
        body: new URLSearchParams({ client_id: this.client, ...fields }),
      },
      false,
      this.transport,
    )
  }
  async start() {
    const r = await this.post('device/code', { scope: 'repo read:org' })
    check(
      r.verification_uri === 'https://github.com/login/device' &&
        r.device_code &&
        r.user_code &&
        r.interval >= 1 &&
        r.expires_in > r.interval,
      'GitHub 暂时无法发起登录。',
    )
    this.device = r.device_code
    this.until = Date.now() + 1000 * r.expires_in
    this.interval = 1000 * r.interval
    this.next = Date.now() + this.interval
    return { code: r.user_code, wait: this.interval }
  }
  async poll() {
    check(this.device && Date.now() < this.until, '登录已过期，请重试。')
    if (Date.now() < this.next) return { wait: this.next - Date.now() }
    const r = await this.post('oauth/access_token', {
      device_code: this.device,
      grant_type: 'urn:ietf:params:oauth:grant-type:device_code',
    })
    if (['slow_down', 'authorization_pending'].includes(r.error)) {
      if (r.error === 'slow_down') this.interval = Math.max(this.interval + 5000, (r.interval || 0) * 1000)
      this.next = Date.now() + this.interval
      return { wait: this.interval }
    }
    this.device = null
    const scopes = String(r.scope).split(/[,\s]+/)
    check(
      r.access_token &&
        r.token_type?.toLowerCase() === 'bearer' &&
        scopes.includes('repo') &&
        scopes.some((s) => ['read:org', 'write:org', 'admin:org'].includes(s)),
      '登录取消、过期或未授予所需权限。',
    )
    return { token: r.access_token }
  }
}
class GitHub {
  constructor(token, transport) {
    check(token, '请先登录 GitHub。')
    this.token = token
    this.transport = transport
  }
  call(path, method = 'GET', body, missing) {
    return request(
      api + path,
      {
        method,
        headers: {
          Authorization: 'Bearer ' + this.token,
          'User-Agent': 'Daypick-Windows',
          Accept: 'application/vnd.github+json',
          'Content-Type': 'application/json',
        },
        body: JSON.stringify(body),
      },
      missing,
      this.transport,
    )
  }
  async list(path) {
    const all = []
    for (let i = 1; i <= 100; i++) {
      const batch = await this.call(path + (path.includes('?') ? '&' : '?') + 'per_page=100&page=' + i)
      check(Array.isArray(batch))
      all.push(...batch)
      if (batch.length < 100) return all
    }
    throw Error('列表过长，请在 GitHub 中管理。')
  }
  async me() {
    return person(await this.call('/user'))
  }
  async invitations() {
    return (await this.list('/user/repository_invitations')).map((i) => ({
      id: i.id,
      repo: repoName(i.repository.full_name),
      from: i.inviter?.login,
    }))
  }
  async answer(id, repo, accept) {
    check(
      (await this.invitations()).some((i) => i.id === id && i.repo === repo),
      '邀请已经变更。',
    )
    return this.call('/user/repository_invitations/' + id, accept ? 'PATCH' : 'DELETE')
  }
  async create(name) {
    check(
      /^[A-Za-z0-9_-][A-Za-z0-9_.-]{0,99}$/.test(name),
      '仓库名只能使用英文字母、数字、点、下划线和连字符。',
    )
    return repoName(
      (await this.call('/user/repos', 'POST', { name, private: true, auto_init: true })).full_name,
    )
  }
  repo(name) {
    return new GitRepo(this, repoName(name))
  }
}
class GitRepo {
  constructor(client, name) {
    this.name = name
    this.call = (path, ...args) => client.call('/repos/' + name + path, ...args)
  }
  async info() {
    const r = await this.call('')
    check(repoName(r.full_name) === this.name && Number.isSafeInteger(r.id), '仓库地址已变更，请重新核对。')
    return {
      name: this.name,
      id: r.id,
      private: r.private,
      admin: r.permissions?.admin === true,
      write: r.permissions?.push === true && !r.archived,
    }
  }
  async people() {
    const rows = []
    for (let page = 1; page <= 100; page++) {
      const list = await this.call('/collaborators?per_page=100&page=' + page)
      rows.push(...list.map((m) => ({ ...person(m), role: m.role_name })))
      if (list.length < 100) return rows
    }
    throw Error('协作者数量过多。')
  }
  async invite(login, id) {
    const info = await this.info()
    check(info.id === id && info.admin && info.write, '仅仓库管理员可以邀请成员。')
    check(/^[A-Za-z0-9][A-Za-z0-9-]{0,38}$/.test(login), '请填写正确的 GitHub 用户名。')
    const existing = await this.call('/collaborators/' + login + '/permission', 'GET', undefined, true)
    check(!existing || existing.permission === 'none', '对方已有仓库权限，未修改其角色。')
    await this.call('/collaborators/' + login, 'PUT', { permission: 'push' })
  }
  async head() {
    const r = await this.call('/git/ref/heads/daypick-sync', 'GET', undefined, true)
    if (!r) return ''
    check(r.ref === 'refs/heads/daypick-sync' && r.object.type === 'commit' && sha(r.object.sha))
    return r.object.sha
  }
  async read(rev) {
    check(sha(rev))
    const c = await this.call('/git/commits/' + rev)
    check(c.sha === rev && sha(c.tree.sha))
    const tree = await this.call('/git/trees/' + c.tree.sha)
    const f = tree.tree[0]
    check(
      !tree.truncated &&
        tree.tree.length === 1 &&
        f.path === 'daypick.enc' &&
        f.mode === '100644' &&
        f.type === 'blob' &&
        sha(f.sha) &&
        f.size <= 33554432,
      '同步分支含有其他文件或格式不匹配，操作已停止。',
    )
    const blob = await this.call('/git/blobs/' + f.sha)
    check(blob.encoding === 'base64' && blob.sha === f.sha)
    const bytes = Buffer.from(blob.content, 'base64')
    check(bytes.length === f.size)
    return bytes
  }
  async stage(bytes, parent) {
    check((!parent || sha(parent)) && bytes.subarray(0, 4).toString() === 'DPK1')
    const blob = await this.call('/git/blobs', 'POST', {
      encoding: 'base64',
      content: bytes.toString('base64'),
    })
    check(sha(blob.sha))
    const tree = await this.call('/git/trees', 'POST', {
      tree: [{ mode: '100644', type: 'blob', path: 'daypick.enc', sha: blob.sha }],
    })
    check(sha(tree.sha))
    const actor = { name: 'Daypick', email: 'sync@daypick.invalid' }
    const c = await this.call('/git/commits', 'POST', {
      message: 'Encrypted snapshot',
      tree: tree.sha,
      parents: parent ? [parent] : [],
      author: actor,
      committer: actor,
    })
    check(sha(c.sha))
    return c.sha
  }
  async publish(next, base) {
    check(sha(next) && (await this.head()) === base, '仓库已变化，请重新同步。')
    // Only advance the encrypted branch. A racing sibling commit cannot be fast-forwarded.
    if (!base) await this.call('/git/refs', 'POST', { ref: 'refs/heads/daypick-sync', sha: next })
    else await this.call('/git/refs/heads/daypick-sync', 'PATCH', { sha: next, force: false })
  }
}
module.exports = { DeviceLogin, GitHub, repoName, person, sha }
