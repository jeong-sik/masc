import test from 'node:test'
import assert from 'node:assert/strict'
import { EventEmitter } from 'node:events'
import { mkdtemp, readFile, writeFile, link, rm } from 'node:fs/promises'
import { dirname, join, resolve } from 'node:path'
import { homedir, tmpdir } from 'node:os'
import { waveHeader } from '../audio.mjs'
import { musicLibrary } from '../music-workbench.mjs'
import { studioCommand } from '../studio-command.mjs'
import { loadSubstituted } from './helpers/substituted-module.mjs'

async function editor(t, root, project, openPlayback) {
  const process = new EventEmitter()
  process.stdin = Object.assign(new EventEmitter(), { setRawMode() {}, resume() {}, pause() {} })
  process.stdout = Object.assign(new EventEmitter(), { columns: 80, rows: 24, write() {} })
  const controller = new AbortController()
  const { viewStudioAudio } = await loadSubstituted(new URL('../studio-audio-tui.mjs', import.meta.url),
    { mkdtemp, writeFile, link, rm, dirname, join, resolve, homedir, tmpdir, emitKeypressEvents() {},
      ...(openPlayback ? { openPlayback } : {}) }, { globals: { process } })
  const done = viewStudioAudio(project, { projectRoot: root, signal: controller.signal })
  t.after(async () => { controller.abort(); await done })
  const press = (text, name, flags = {}) => process.stdin.emit('keypress', text, { name, ...flags })
  const command = text => { press(':'); press(text); press('\r', 'return') }
  return { done, command, press }
}

test('the audio editor auditions its unsaved range, saves and reopens in the library, and exports the same edit', async t => {
  const root = await mkdtemp(join(tmpdir(), 'masc-wave-keys-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const samples = Buffer.alloc(100 * 4)
  for (let i = 0; i < samples.length; i += 2) samples.writeInt16LE(8000, i)
  const original = Buffer.concat([waveHeader(samples.length, 1000), samples])
  const run = request => studioCommand(root, request)
  const initial = await run({ op: 'import', name: 'drums.wav', data: original.toString('base64') })
  let requestAudition
  const heard = new Promise(resolve => { requestAudition = resolve })
  const first = await editor(t, root, initial, ({ path, signal, onEvent }) => {
    const ready = readFile(path).then(bytes => {
      requestAudition({ bytes, path }); onEvent({ kind: 'playing', currentTime: 0 })
    })
    return { ready, completion: new Promise(resolve => signal.addEventListener('abort', resolve)), status() {} }
  })
  first.command('range 20ms 80ms')
  first.command('gain -6')
  first.command('fades 3 4')
  first.press('', 'right', { shift: true })
  first.press('', 'tab'); first.press('', 'left', { shift: true })
  first.press('u', 'u'); first.press('y', 'y')
  first.press(' ', 'space')
  const preview = await heard
  assert.equal(preview.bytes.readUInt32LE(40), 58 * 4)
  assert.equal(preview.bytes.readInt16LE(44), 0)
  assert.equal(preview.bytes.readInt16LE(44 + 8 * 4), Math.round(8000 * 10 ** (-6 / 20)))
  first.press(' ', 'space'); first.press('q', 'q'); await first.done
  await assert.rejects(readFile(preview.path), { code: 'ENOENT' })
  const library = await musicLibrary({ projectRoot: root, sessionRoot: join(root, 'takes') })
  const row = library.entries.find(entry => entry.id === initial.id)
  const saved = await run({ op: 'open', id: row.id })
  assert.deepEqual(saved.audio.edit, { startFrame: 21, endFrame: 79, gainDb: -6, fadeInFrames: 3, fadeOutFrames: 4 })
  const reopened = await editor(t, root, saved)
  const target = join(root, 'edited wave.wav'), source = join(root, 'original.wav')
  reopened.command('wav ' + target)
  reopened.command('original ' + source)
  reopened.command('range 30 40'); reopened.command('wav ' + target)
  reopened.press('u', 'u'); reopened.press('q', 'q'); await reopened.done
  assert.deepEqual(await readFile(target), preview.bytes)
  assert.deepEqual(await readFile(source), original)
})

test('a stale audio edit can save a copy without replacing the newer shared edit', async t => {
  const root = await mkdtemp(join(tmpdir(), 'masc-wave-conflict-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const data = Buffer.concat([waveHeader(16, 48000), Buffer.alloc(16)]).toString('base64')
  const run = req => studioCommand(root, req)
  const project = await run({ op: 'import', name: 'rhythm.wav', data })
  const view = await editor(t, root, project)
  await run({ op: 'save', id: project.id, revision: project.revision, audioEdit: { ...project.audio.edit, gainDb: -2 } })
  view.command('gain -4'); view.press('s', 's')
  view.command('save-as Other take'); view.press('q', 'q'); await view.done
  const fork = (await run({ op: 'list' })).projects.find(row => row.title === 'Other take')
  assert.equal((await run({ op: 'open', id: project.id })).audio.edit.gainDb, -2)
  assert.equal((await run({ op: 'open', id: fork.id })).audio.edit.gainDb, -4)
})
