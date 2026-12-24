import test from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdtemp, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { newProject } from '../sequencer-project.mjs'
import { studioCommand } from '../studio-command.mjs'

const cli = fileURLToPath(new URL('../studio-command-cli.mjs', import.meta.url))
function request(root, command, inject) {
  const args = []
  if (inject) {
    const preload = `import fs from 'node:fs/promises'; import {syncBuiltinESMExports} from 'node:module';
      ${inject}
      syncBuiltinESMExports();`
    args.push('--import', 'data:text/javascript;base64,' + Buffer.from(preload).toString('base64'))
  }
  const child = spawnSync(process.execPath, [...args, cli, '--project-root', root], {
    input: JSON.stringify(command), encoding: 'utf8',
  })
  assert.equal(child.status, 0, child.stderr)
  return JSON.parse(child.stdout)
}

async function workspace(t) {
  const root = await mkdtemp(join(tmpdir(), 'studio-save-receipt-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  return root
}

test('Studio rejects invalid edits and blank forks before publishing', async t => {
  const root = await workspace(t)
  const song = await studioCommand(root, { op: 'new', title: 'Receipt' })
  const target = { id: song.id, revision: song.revision }
  await assert.rejects(studioCommand(root, { op: 'save', ...target, parts: 17 }), { studioSaveDisposition: 'rejected' })
  const response = request(root, { op: 'save-as', ...target, title: ' ' })
  assert.deepEqual(response, { ok: false, code: 'invalid', error: 'Name the new project', save_disposition: 'rejected' })
  assert.equal((await studioCommand(root, { op: 'open', id: song.id })).revision, song.revision)
  assert.equal((await studioCommand(root, { op: 'list' })).projects.length, 1)
  assert.equal(Object.hasOwn(request(root, { op: 'open', id: 'bad' }), 'save_disposition'), false)
})

test('a new song that cannot be named is refused, and one that may be there already is not', async t => {
  const root = await workspace(t)
  assert.equal(request(root, { op: 'new', title: ' ' }).save_disposition, 'rejected')
  const response = request(root, { op: 'new', title: 'Published' }, `
    const rename = fs.rename;
    fs.rename = async (src, dst) => {
      await rename(src, dst);
      throw Object.assign(new Error('Simulated failure'), {code:'EIO'});
    };`)
  assert.equal(response.save_disposition, 'unconfirmed')
  assert.deepEqual((await studioCommand(root, { op: 'list' })).projects.map(({ title }) => title), ['Published'])
})

test('the successor remains published after the fast-path rename fails', async t => {
  const root = await workspace(t)
  const song = await studioCommand(root, { op: 'new', title: 'Published' })
  const parts = song.parts.map(part => ({ ...part, name: 'Saved part' }))
  const response = request(root, { op: 'save', id: song.id, revision: song.revision, parts }, `
    const rename = fs.rename;
    fs.rename = async (src, dst) => {
      if (dst.endsWith('/document.json')) throw Object.assign(new Error('Simulated failure'), {code:'EIO'});
      return rename(src,dst);
    };`)
  assert.equal(response.ok, false)
  assert.equal(response.save_disposition, 'unconfirmed')
  const reopened = await studioCommand(root, { op: 'open', id: song.id })
  assert.notEqual(reopened.revision, song.revision)
  assert.deepEqual(reopened.parts, parts)
})

test('reopening a published native fork can fail after its new entry is visible', async t => {
  const root = await workspace(t)
  await writeFile(join(root, 'source.json'), JSON.stringify(newProject()))
  const id = 'native-' + Buffer.from('source.json').toString('base64url')
  const song = await studioCommand(root, { op: 'open', id })
  const response = request(root, { op: 'save-as', id, revision: song.revision, title: 'Retained copy' }, `
    const open = fs.open;
    fs.open = async (file, ...args) => {
      if (/\\/phrase-[\\da-f-]+\\.json$/.test(file)) throw Object.assign(new Error('Simulated missing input'), {code:'ENOENT'});
      return open(file, ...args);
    };`)
  assert.equal(response.code, 'missing')
  assert.equal(response.save_disposition, 'unconfirmed')
  const copied = (await studioCommand(root, { op: 'list' })).projects.find(item => item.id !== id)
  assert.equal((await studioCommand(root, { op: 'open', id: copied.id })).title, 'Retained copy')
})

test('a failed restore after claiming the native project cannot report a clean conflict', async t => {
  const root = await workspace(t)
  await writeFile(join(root, 'source.json'), JSON.stringify(newProject()))
  const id = 'native-' + Buffer.from('source.json').toString('base64url')
  const song = await studioCommand(root, { op: 'open', id })
  const response = request(root, { op: 'save', id, revision: song.revision }, `
    const readFile = fs.readFile;
    const link = fs.link;
    fs.readFile = (file, ...args) => file.endsWith('/previous.json') ? Promise.resolve(Buffer.from('changed')) : readFile(file, ...args);
    fs.link = (src, dst) => src.endsWith('/previous.json') ? Promise.reject(Object.assign(new Error('Restore I/O failure'), {code:'EIO'})) : link(src,dst);`)
  assert.equal(response.ok, false)
  assert.notEqual(response.code, 'conflict')
  assert.equal(response.save_disposition, 'unconfirmed')
  await assert.rejects(studioCommand(root, { op: 'open', id }), { code: 'ENOENT' })
})
