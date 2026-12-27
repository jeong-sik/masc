import assert from 'node:assert/strict'
import { mkdir, mkdtemp, readFile, readdir, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test, type TestContext } from 'node:test'
import { inTheWay, put } from '../src/carry/folder.ts'
import { tar } from '../src/carry/tar.ts'

async function workspace(t: TestContext) {
  const out = await mkdtemp(join(tmpdir(), 'design-publish-'))
  t.after(() => rm(out, { recursive: true, force: true }))
  return out
}

const first = { name: 'loaf', version: '1.0.0' }
const file = 'loaf-1.0.0.tar'
const parcel = (path: string, text: string) => ({ name: 'loaf/' + path, data: Buffer.from(text) })
const page = parcel('page.html', 'first')
const part = parcel('parts/day.html', 'day')

test('a later export without the part leaves the entire first release untouched', async t => {
  const out = await workspace(t)
  await put(out, first, [page, part])
  await assert.rejects(put(out, { ...first, version: '2.0.0' }, [parcel('page.html', 'next')]), { code: 'EEXIST' })
  assert.deepEqual((await readdir(out)).sort(), [first.name, file])
  for (const p of [page, part]) assert.deepEqual(await readFile(join(out, p.name)), p.data)
  assert.deepEqual(await readFile(join(out, file)), tar([page, part]))
})

test('a file or directory arriving after the CLI check keeps its archive path', async t => {
  const out = await workspace(t)
  const archive = join(out, file)
  assert.equal(inTheWay(out, first), undefined)
  await writeFile(archive, 'already here')
  await assert.rejects(put(out, first, [page]), { code: 'EEXIST' })
  assert.deepEqual(await readdir(out), [file])
  assert.equal(await readFile(archive, 'utf8'), 'already here')

  const other = await workspace(t)
  assert.equal(inTheWay(other, first), undefined)
  await mkdir(join(other, file))
  await assert.rejects(put(other, first, [page]), { code: 'EEXIST' })
  assert.deepEqual(await readdir(other), [file])
  assert.deepEqual(await readdir(join(other, file)), [])
})

test('an empty directory arriving after the CLI check is left alone', async t => {
  const out = await workspace(t)
  assert.equal(inTheWay(out, first), undefined)
  await mkdir(join(out, first.name))
  await assert.rejects(put(out, first, [page]), { code: 'EEXIST' })
  assert.deepEqual(await readdir(out), [first.name])
  assert.deepEqual(await readdir(join(out, first.name)), [])
})

test('a missing staged folder rolls back only the new archive and reservation', async t => {
  const out = await workspace(t)
  await assert.rejects(put(out, first, []), { code: 'ENOENT' })
  assert.deepEqual(await readdir(out), [])
})

test('two simultaneous exports leave one matching folder and tar', async t => {
  const out = await workspace(t)
  const candidates = [[page, part], [parcel('page.html', 'second')]]
  const results = await Promise.allSettled(candidates.map(files => put(out, first, files)))
  assert.deepEqual(results.map(r => r.status).sort(), ['fulfilled', 'rejected'])
  const winner = candidates[results.findIndex(r => r.status === 'fulfilled')]
  assert.ok(winner)
  assert.deepEqual(await readFile(join(out, file)), tar(winner))
  assert.deepEqual((await readdir(out)).sort(), [first.name, file])
  for (const p of winner) assert.deepEqual(await readFile(join(out, p.name)), p.data)
  assert.deepEqual((await readdir(join(out, first.name))).sort(), winner.includes(part) ? ['page.html', 'parts'] : ['page.html'])
})
