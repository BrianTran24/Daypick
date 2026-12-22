'use strict'
const crypto = require('node:crypto')
const derive = require('node:util').promisify(crypto.pbkdf2)
const { AppError, check, text, storyID, validate, same, merge } = require('./model.cjs')
const { sha } = require('./github.cjs')
const limit = 32 * 1024 * 1024
function key(pass, salt) {
  check(typeof pass === 'string' && pass.trim().length >= 12, 'Enter a workspace passphrase of at least 12 characters.')
  return derive(pass.normalize('NFC'), salt, 600000, 32, 'sha256')
}
async function seal(value, pass) {
  const clear = Buffer.from(JSON.stringify({ version: 1, repos: value }))
  check(clear.length + 48 <= limit, 'The workspace exceeds 32 MB.')
  const head = Buffer.concat([Buffer.from('DPK1'), crypto.randomBytes(28)])
  const c = crypto.createCipheriv('aes-256-gcm', await key(pass, head.subarray(4, 20)), head.subarray(20))
  c.setAAD(head)
  return Buffer.concat([head, c.update(clear), c.final(), c.getAuthTag()])
}
async function open(bytes, pass) {
  check(
    bytes.length > 48 && bytes.length <= limit && bytes.subarray(0, 4).toString() === 'DPK1',
    'Unsupported encryption format.',
  )
  const d = crypto.createDecipheriv(
    'aes-256-gcm',
    await key(pass, bytes.subarray(4, 20)),
    bytes.subarray(20, 32),
  )
  d.setAAD(bytes.subarray(0, 32))
  d.setAuthTag(bytes.subarray(-16))
  let raw
  try {
    raw = Buffer.concat([d.update(bytes.subarray(32, -16)), d.final()]).toString('utf8')
  } catch {
    throw new AppError('The passphrase is incorrect or the encrypted file is damaged. Nothing was changed.')
  }
  const record = JSON.parse(raw, (_, v) => {
    check(
      typeof v !== 'number' || (Number.isFinite(v) && (!Number.isInteger(v) || Number.isSafeInteger(v))),
      'A value is outside the compatible range. Nothing was changed.',
    )
    return v
  })
  check(record.version === 1 && record.repos)
  return record.repos
}
function validDirectory(index) {
  check(
    index.format === 2 &&
      Array.isArray(index.stories) &&
      index.stories.length > 0 &&
      Array.isArray(index.order),
  )
  const ids = new Set(index.stories.map((s) => s.id)),
    lines = index.stories.flatMap((s) => s.lines)
  check(
    ids.size === index.stories.length &&
      lines.length === index.order.length &&
      new Set(index.order).size === lines.length &&
      new Set(lines).size === lines.length &&
      lines.every((id) => index.order.includes(id)),
  )
  for (const s of index.stories)
    check(
      text(s.id) &&
        text(s.name) &&
        sha(s.revision) &&
        Array.isArray(s.lines) &&
        s.lines.length > 0 &&
        s.lines.every((id) => text(id) && (!ids.has(id) || id === s.id)),
    )
  if (index.signatures) check(typeof index.signatures === 'object' && !Array.isArray(index.signatures))
  return index
}
function signatureOK(s) {
  return text(s) && s.trim() === s && s.length <= 40 && !/[\p{Cc}\p{Cf}\p{Bidi_Control}]/u.test(s)
}
function names(dir) {
  return Object.fromEntries(
    Object.entries(dir.signatures || {}).filter(([id, name]) => /^[1-9]\d*$/.test(id) && signatureOK(name)),
  )
}
async function catalog(repo, pass) {
  check(typeof pass === 'string' && pass.trim().length >= 12, 'Enter a workspace passphrase of at least 12 characters.')
  const head = await repo.head()
  if (!head) return { head, index: { format: 2, stories: [], order: [] } }
  const raw = await open(await repo.read(head), pass)
  if (!Array.isArray(raw)) return { head, index: validDirectory(raw) }
  const legacy = validate(raw)
  const stories = [...new Set(legacy.map(storyID))].map((id) => {
    const lines = legacy.filter((l) => storyID(l) === id)
    return { id, name: lines[0].name, lines: lines.map((l) => l.id), revision: head }
  })
  return { head, index: validDirectory({ format: 2, stories, order: legacy.map((l) => l.id) }), legacy }
}
async function readStory(repo, pass, cat, id) {
  const entry = cat.index.stories.find((s) => s.id === id)
  check(entry, 'The story was removed from the repository. Your local copy was kept.')
  const lines = cat.legacy
    ? cat.legacy.filter((l) => storyID(l) === id)
    : validate(await open(await repo.read(entry.revision), pass))
  check(
    same(
      entry.lines,
      lines.map((l) => l.id),
    ) && lines.every((l) => storyID(l) === id && l.name === entry.name),
    'The story doesn’t match the repository catalog.',
  )
  return lines
}
async function write(repo, pass, cat, lines, signature) {
  check(!cat.legacy, 'The legacy full-repository snapshot is read-only. Upgrade on your Mac first, then sync.')
  const index = structuredClone(cat.index)
  let parent = cat.head
  if (lines) {
    validate(lines)
    const id = storyID(lines[0])
    check(lines.every((l) => storyID(l) === id))
    parent = await repo.stage(await seal(lines, pass), parent)
    const record = { id, name: lines[0].name, lines: lines.map((l) => l.id), revision: parent }
    const old = index.stories.find((s) => s.id === id)
    if (old) Object.assign(old, record)
    else index.stories.push(record)
    const all = index.stories.flatMap((s) => s.lines)
    index.order = [
      ...index.order.filter((i) => all.includes(i)),
      ...all.filter((i) => !index.order.includes(i)),
    ]
  }
  if (signature) {
    check(
      signatureOK(signature.name) && Number.isSafeInteger(signature.id) && signature.id > 0,
      'A signature must be 1 to 40 characters.',
    )
    index.signatures = { ...index.signatures, [String(signature.id)]: signature.name }
  }
  const head = await repo.stage(await seal(validDirectory(index), pass), parent)
  await repo.publish(head, cat.head)
  return { head, index }
}
async function synchronize(repo, pass, link, local, canWrite, otherLines = []) {
  const cat = await catalog(repo, pass)
  const remote = await readStory(repo, pass, cat, link.id)
  const result = merge(link.base, local, remote)
  check(result.every((line) => storyID(line) === link.id))
  check(
    result.every((line) => line.name === remote[0].name && line.nameChangedAt === remote[0].nameChangedAt),
    'The shared story name has changed. Check it on your Mac, then sync again.',
  )
  validate([...otherLines, ...result])
  const changed = !same(remote, result)
  if (changed) {
    check(canWrite, 'This account doesn’t have write access. Your local changes were kept.')
    await write(repo, pass, cat, result)
  }
  return { lines: result, signatures: names(cat.index), changed }
}
module.exports = { seal, open, catalog, names, readStory, write, synchronize, validDirectory }
