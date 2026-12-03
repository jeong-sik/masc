import test from 'node:test'
import assert from 'node:assert/strict'
import { EventEmitter } from 'node:events'
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { join, resolve } from 'node:path'
import { tmpdir, homedir } from 'node:os'
import { randomUUID } from 'node:crypto'
import { studioCommand } from '../studio-command.mjs'
import { exportMidiSource, midiSourceFromEvents, importMidiSource, midiSourcePattern } from '../midi-source.mjs'
import { loadSubstituted } from './helpers/substituted-module.mjs'

async function editor(t, root, project, positions = new Map(), owners = {}, columns = 80) {
  const played = [], process = new EventEmitter()
  process.env = {}
  process.stdin = Object.assign(new EventEmitter(), { setRawMode() {}, resume() {}, pause() {} })
  process.stdout = Object.assign(new EventEmitter(), { columns, rows: 24, write() {} })
  const { viewStudio } = await loadSubstituted(new URL('../studio-tui.mjs', import.meta.url), {
    emitKeypressEvents() {}, mkdtemp, writeFile, join, resolve, tmpdir, homedir, randomUUID,
    ...owners,
    StudioNoteAudition: class { note(channel, program, n) { played.push({ channel, program, pitch: n.pitch }) }; stop() {} },
  }, { globals: { process } })
  const controller = new AbortController()
  const done = viewStudio(project, { projectRoot: root, studioPositions: positions, signal: controller.signal })
  t.after(async () => { controller.abort(); await done })
  const press = (text, name, flags = {}) => process.stdin.emit('keypress', text, { name, ...flags })
  const command = text => { press(':'); press(text); press('\r', 'return') }
  return { press, command, played, done }
}

test('the Studio editor saves bass and drum notes, retains position, and exports both authored parts', async t => {
  const root = await mkdtemp(join(tmpdir(), 'studio-keys-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const project = await studioCommand(root, { op: 'new', title: 'Rhythm section' })
  const positions = new Map()
  const first = await editor(t, root, project, positions)
  first.command('bass Bass')
  first.press('\r', 'return')
  first.press('', 'right', { shift: true })
  first.press('x', 'x'); first.press('u', 'u'); first.press('y', 'y'); first.press('u', 'u')
  first.command('drums Kit'); first.press('\r', 'return')
  const target = join(root, 'arranged.mid')
  first.command('midi ' + target); first.press('q', 'q')
  await first.done
  assert.deepEqual(first.played.map(n => [n.channel, n.program]), [[1,33],[1,33],[9,0]])
  const saved = await studioCommand(root, { op: 'open', id: project.id })
  const bass = saved.parts.find(p => p.name === 'Bass'), drums = saved.parts.find(p => p.name === 'Kit')
  assert.equal(bass.notes[0].tick, project.ppq / 4)
  assert.equal(bass.program, 33); assert.equal(drums.channel, 9)
  assert.equal(drums.notes[0].tick, project.ppq / 4)
  const performance = midiSourcePattern(importMidiSource(await readFile(target)))
  assert.deepEqual(performance.notes.map(n => n.channel), [1,9])
  const second = await editor(t, root, saved, positions)
  second.press('x', 'x'); second.press('q', 'q'); await second.done
  const reopened = await studioCommand(root, { op: 'open', id: project.id })
  assert.equal(reopened.parts.find(p => p.name === 'Kit').notes.length, 0)
  assert.equal(reopened.parts.find(p => p.name === 'Bass').notes.length, 1)
})

test('source-editor gestures retain the original SMF and save the edited note', async t => {
  const root = await mkdtemp(join(tmpdir(), 'studio-source-keys-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const bytes = Buffer.from(exportMidiSource(midiSourceFromEvents([
    { kind: 'channel', tick: 0, bytes: [0x90, 60, 81] },
    { kind: 'channel', tick: 480, bytes: [0x80, 60, 12] },
    { kind: 'meta', tick: 480, type: 0x2f, data: [] },
  ], { ppq: 480 })))
  const project = await studioCommand(root, { op: 'import', name: 'phrase.mid', data: bytes.toString('base64') })
  const ui = await editor(t, root, project)
  ui.press('', 'up', { shift: true }); ui.press(']'); ui.press('+')
  ui.command('original ' + join(root, 'original.mid')); ui.press('q', 'q')
  await ui.done
  const saved = await studioCommand(root, { op: 'open', id: project.id })
  const [note] = saved.tracks[0].notes
  assert.deepEqual([note.pitch, note.duration, note.velocity], [61, 600, 82])
  assert.deepEqual(await readFile(join(root, 'original.mid')), bytes)
})

test('entering a note over a loop updates the next pass without replacing the playback owner', async t => {
  const root = await mkdtemp(join(tmpdir(), 'studio-loop-keys-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const project = await studioCommand(root, { op: 'new', title: 'Loop session' })
  const parts = structuredClone(project.parts)
  parts[0].notes = [{ tick: 0, duration: project.ppq * 4, pitch: 60, velocity: 56 }]
  const saved = await studioCommand(root, { op: 'save', id: project.id, revision: project.revision, parts })
  let ready, replaced, owners = 0
  const started = new Promise(resolve => { ready = resolve })
  const scheduled = new Promise(resolve => { replaced = resolve })
  let ended = false
  const ui = await editor(t, root, saved, new Map(), {
    async playStudio(data, { signal, scheduleLoop, beforeStart, onHandle, onEvent }) {
      if (scheduleLoop) {
        const accepted = scheduleLoop('prepared.wav', { offsetFrames: 0, frameCount: 44100 })
        assert.ok(accepted); await accepted
        replaced(midiSourcePattern(importMidiSource(Buffer.from(data, 'base64'))).notes)
        return
      }
      await beforeStart()
      owners++
      const event = () => onEvent({ kind: 'playing', currentTime: 0.05 })
      onHandle({ status: event, replaceLoop: async () => {} })
      event(); ready()
      await new Promise(resolve => signal.addEventListener('abort', resolve, { once: true }))
      ended = true
    },
  })
  ui.press('l','l'); ui.press(' ','space'); await started
  ui.press('', 'up'); ui.press('', 'right'); ui.press('\r', 'return')
  const notes = await scheduled
  assert.equal(ended, false); assert.equal(owners, 1)
  assert.ok(notes.some(n => n.pitch === 61 && n.start === project.ppq / 4))
  ui.press('q','q'); await ui.done; assert.ok(ended)
})

test('track focus retains notes while applying track controls at compact and wide sizes', async t => {
  for (const columns of [48, 110]) {
    const root = await mkdtemp(join(tmpdir(), 'studio-track-keys-'))
    t.after(() => rm(root, { recursive: true, force: true }))
    const project = await studioCommand(root, { op: 'new', title: 'Retained notes' })
    const parts = structuredClone(project.parts)
    parts[0].notes = [{ tick: 0, duration: project.ppq, pitch: 60, velocity: 72 }]
    const original = await studioCommand(root, { op: 'save', id: project.id, revision: project.revision, parts })
    const ui = await editor(t, root, original, new Map(), {}, columns)
    ui.press('t', 't')
    ui.press('['); ui.press('+'); ui.press('', 'left', { shift: true })
    ui.press('x', 'x'); ui.press('', 'delete')
    ui.press('m', 'm'); ui.press('q', 'q')
    await ui.done
    const loaded = await studioCommand(root, { op: 'open', id: project.id })
    assert.deepEqual(loaded.parts[0].notes, original.parts[0].notes)
    assert.equal(loaded.parts[0].muted, true)
  }
})
