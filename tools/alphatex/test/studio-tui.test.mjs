import test from 'node:test'
import assert from 'node:assert/strict'
import { EventEmitter } from 'node:events'
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { join, resolve } from 'node:path'
import { tmpdir, homedir } from 'node:os'
import { randomUUID } from 'node:crypto'
import * as alphaTab from '@coderline/alphatab'
import { readScore } from '../score-reader.mjs'
import { studioCommand } from '../studio-command.mjs'
import { exportMidiSource, midiSourceFromEvents, importMidiSource, midiSourcePattern } from '../midi-source.mjs'
import { loadSubstituted } from './helpers/substituted-module.mjs'
import { powerTabFixture } from './powertab-fixture.mjs'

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

test('step entry writes exact straight, dotted, double-dotted and triplet notes with a rest between attacks', async t => {
  const root = await mkdtemp(join(tmpdir(), 'studio-step-rhythm-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const project = await studioCommand(root, { op: 'new', title: 'Step phrase' })
  const positions = new Map()
  const ui = await editor(t, root, project, positions)
  ui.press('3'); ui.press('i')
  ui.press('4'); ui.press('d'); ui.press('i')
  ui.press('D'); ui.press('i')
  ui.press('j'); ui.press('r'); ui.press('i')
  ui.press('j'); ui.press('\r', 'return'); ui.press('\r', 'return')
  ui.command('midi ' + join(root, 'step.mid'))
  ui.press('q', 'q'); await ui.done
  const saved = await studioCommand(root, { op: 'open', id: project.id })
  const expected = [[0,960], [960,720], [1680,840], [2840,320], [3160,480]]
  assert.deepEqual(saved.parts[0].notes.map(n => [n.tick, n.duration]), expected)
  const exported = midiSourcePattern(importMidiSource(await readFile(join(root, 'step.mid'))))
  assert.deepEqual(exported.notes.map(n => [n.start, n.duration]), expected)
  assert.equal(positions.get(project.id).tick, 3160)
})

test('rest from inside a note ends at its original release and keeps the next attack in place', async t => {
  const root = await mkdtemp(join(tmpdir(), 'studio-rest-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const project = await studioCommand(root, { op: 'new', title: 'Rhythm edit' })
  const parts = structuredClone(project.parts)
  parts[0].notes = [{ tick: 0, duration: 400, pitch: 60, velocity: 52 }, { tick: 700, duration: 180, pitch: 60, velocity: 72 }]
  const before = await studioCommand(root, { op: 'save', id: project.id, revision: project.revision, parts })
  const ui = await editor(t, root, before)
  ui.press('', 'right'); ui.press('5')
  ui.press('r'); ui.press('i'); ui.press('q', 'q'); await ui.done
  const saved = await studioCommand(root, { op: 'open', id: project.id })
  const actual = saved.parts[0].notes.map(n => [n.tick, n.duration, n.velocity]).sort((a, b) => a[0] - b[0])
  assert.deepEqual(actual, [[400,240,96], [700,180,72]])
})

test('tying an authored part is one undoable edit and a rejected tie leaves the redo entry intact', async t => {
  const root = await mkdtemp(join(tmpdir(), 'studio-part-tie-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const project = await studioCommand(root, { op: 'new', title: 'Rhythm edit' })
  const parts = structuredClone(project.parts)
  parts[0].notes = [
    { tick: 0, duration: 240, pitch: 60, velocity: 41 },
    { tick: 240, duration: 120, pitch: 60, velocity: 90 },
    { tick: 240, duration: 90, pitch: 61, velocity: 81 },
    { tick: 480, duration: 120, pitch: 60, velocity: 88 },
  ]
  const before = await studioCommand(root, { op: 'save', id: project.id, revision: project.revision, parts })
  const ui = await editor(t, root, before)
  ui.press('='); ui.press('u', 'u'); ui.command('midi ' + join(root, 'undo.mid'))
  ui.press('', 'up'); ui.press('='); ui.press('y', 'y'); ui.press('q', 'q'); await ui.done
  const original = midiSourcePattern(importMidiSource(await readFile(join(root, 'undo.mid'))))
  original.notes.sort((a, b) => a.start - b.start || a.pitch - b.pitch)
  assert.deepEqual(original.notes.map(n => [n.start, n.duration, n.pitch, n.velocity]),
    parts[0].notes.map(n => [n.tick, n.duration, n.pitch, n.velocity]))
  const saved = await studioCommand(root, { op: 'open', id: project.id })
  assert.deepEqual(saved.parts[0].notes, [{ ...parts[0].notes[0], duration: 360 }, ...parts[0].notes.slice(2)])
})

test('source rhythm selectors prepare the next input, a applies explicitly, and one undo restores a tied attack', async t => {
  const root = await mkdtemp(join(tmpdir(), 'studio-source-tie-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const data = Buffer.from(exportMidiSource(midiSourceFromEvents([
    { kind: 'channel', tick: 0, bytes: [0x90, 62, 81] },
    { kind: 'channel', tick: 120, bytes: [0x80, 62, 7] },
    { kind: 'channel', tick: 120, bytes: [0x90, 62, 66] },
    { kind: 'channel', tick: 240, bytes: [0x80, 62, 13] },
    { kind: 'meta', tick: 240, type: 0x2f, data: [] },
  ], { ppq: 480 }))).toString('base64')
  const project = await studioCommand(root, { op: 'import', name: 'keys.mid', data })
  const ui = await editor(t, root, project)
  ui.command('rhythm 1/32 double-dotted')
  ui.press('='); ui.press('u', 'u'); ui.command('midi ' + join(root, 'untied.mid'))
  ui.press('y', 'y'); ui.press('a'); ui.press('q', 'q'); await ui.done
  const untied = midiSourcePattern(importMidiSource(await readFile(join(root, 'untied.mid'))))
  assert.deepEqual(untied.notes.map(n => [n.start, n.duration, n.velocity]), [[0,120,81],[120,120,66]])
  const saved = await studioCommand(root, { op: 'open', id: project.id })
  assert.deepEqual(saved.tracks[0].notes.map(n => [n.tick, n.duration, n.velocity]), [[0,105,81]])
  assert.equal((await studioCommand(root, { op: 'export', id: project.id, format: 'original' })).data, data)
})

test('an unavailable triplet at the source PPQ retains the last exact input length', async t => {
  const root = await mkdtemp(join(tmpdir(), 'studio-odd-ppq-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const data = Buffer.from(exportMidiSource(midiSourceFromEvents([
    { kind: 'channel', tick: 0, bytes: [0x90, 60, 71] },
    { kind: 'channel', tick: 1001, bytes: [0x80, 60, 0] },
    { kind: 'meta', tick: 1001, type: 0x2f, data: [] },
  ], { ppq: 1001 }))).toString('base64')
  const project = await studioCommand(root, { op: 'import', name: 'odd.mid', data })
  const positions = new Map()
  const ui = await editor(t, root, project, positions)
  ui.command('rhythm 1/8 triplet'); ui.press('i'); ui.press('i'); ui.press('q', 'q'); await ui.done
  const saved = await studioCommand(root, { op: 'open', id: project.id })
  assert.deepEqual(saved.tracks[0].notes.map(n => [n.tick, n.duration]), [[0,1001],[1001,1001]])
  assert.equal(positions.get(project.id).tick, 2002)
})

test('the Studio score worker receives the GP notation while the PTB download keeps its own bytes', async t => {
  const root = await mkdtemp(join(tmpdir(), 'studio-ptb-score-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const file = { name: 'Exercise.ptb', data: Buffer.from(powerTabFixture()).toString('base64') }
  const project = await studioCommand(root, { op: 'import', ...file })
  const jobs = []
  const ui = await editor(t, root, project, new Map(), {
    async studioWorker(job) { jobs.push(job); return { lines: ['Guitar'] } },
  })
  ui.press('q', 'q')
  await ui.done
  const job = jobs.find(j => j.kind === 'score')
  assert.equal(job.sourceName, 'Exercise.gp')
  const { score } = readScore(Buffer.from(job.source, 'base64'))
  const note = score.tracks[job.track].staves[0].bars[job.bar].voices[0].beats[0].notes[0]
  assert.deepEqual([note.string, note.fret, note.realValue], [6, 0, 64])
  assert.deepEqual(await studioCommand(root, { op: 'export', id: project.id, format: 'original' }), file)
})

test('rhythm entry leaves Guitar Pro notes intact while an added part accepts step input', async t => {
  const root = await mkdtemp(join(tmpdir(), 'studio-gp-rhythm-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const { score } = readScore(String.raw`\track "Guitar" :4 0.6 0.6 r r`)
  const data = Buffer.from(new alphaTab.exporter.Gp7Exporter().export(score)).toString('base64')
  const project = await studioCommand(root, { op: 'import', name: 'guitar.gp', data })
  const positions = new Map()
  const options = { async studioWorker() { return { lines: ['Guitar'] } } }
  const ui = await editor(t, root, project, positions, options)
  for (const key of ['4', 'a', '=', 'i', 'r']) ui.press(key)
  ui.press('q', 'q'); await ui.done
  const untouched = await studioCommand(root, { op: 'open', id: project.id })
  assert.equal(untouched.revision, project.revision)
  assert.deepEqual(untouched.tracks, project.tracks)
  assert.equal(positions.get(project.id).tick, 0)
  const part = await editor(t, root, untouched, positions, options)
  part.command('bass Bass'); part.press('i'); part.press('q', 'q'); await part.done
  const saved = await studioCommand(root, { op: 'open', id: project.id })
  assert.deepEqual(saved.parts[0].notes.map(n => [n.tick, n.duration, n.pitch]), [[0, project.ppq / 2, 40]])
  assert.equal((await studioCommand(root, { op: 'export', id: project.id, format: 'original' })).data, data)
})

test('a step crossing the next attack leaves the cursor, editable notes and undo stack intact', async t => {
  const root = await mkdtemp(join(tmpdir(), 'studio-step-collision-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const project = await studioCommand(root, { op: 'new', title: 'Pickup' })
  const part = { ...project.parts[0], notes: [{ tick: 480, duration: 120, pitch: 60, velocity: 73 }] }
  const before = await studioCommand(root, { op: 'save', id: project.id, revision: project.revision, parts: [part] })
  const positions = new Map()
  const ui = await editor(t, root, before, positions)
  ui.press('', 'up'); ui.press('\r', 'return'); ui.press('', 'down')
  ui.press('3'); ui.press('i'); ui.press('u', 'u'); ui.press('q', 'q'); await ui.done
  const saved = await studioCommand(root, { op: 'open', id: project.id })
  assert.deepEqual(saved.parts, before.parts)
  assert.equal(positions.get(project.id).tick, 0)
})

test('arrows and note nudges use exact triplets until g changes the straight grid independently', async t => {
  const root = await mkdtemp(join(tmpdir(), 'studio-triplet-grid-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const project = await studioCommand(root, { op: 'new', title: 'Syncopation' })
  const positions = new Map()
  const ui = await editor(t, root, project, positions)
  ui.command('rhythm 1/8 triplet')
  ui.press('i'); ui.press('i'); ui.press('', 'left')
  ui.press('', 'right', { shift: true })
  ui.press('g', 'g'); ui.press('', 'right')
  ui.press('q', 'q'); await ui.done
  const saved = await studioCommand(root, { op: 'open', id: project.id })
  assert.deepEqual(saved.parts[0].notes.map(n => [n.tick, n.duration]), [[0,320], [640,320]])
  assert.equal(positions.get(project.id).tick, 880)
  const reopened = await editor(t, root, saved, positions)
  reopened.press('', 'right'); reopened.press('i'); reopened.press('q', 'q'); await reopened.done
  const final = await studioCommand(root, { op: 'open', id: project.id })
  assert.deepEqual(final.parts[0].notes.map(n => [n.tick, n.duration]), [[0,320], [640,320], [1120,320]])
})

test('Enter and step input only send edits with matching attack and release ports', async t => {
  const root = await mkdtemp(join(tmpdir(), 'studio-entry-port-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const events = [
    { tick: 0, kind: 'channel', bytes: [0xc2, 27] },
    { tick: 480, kind: 'meta', type: 0x21, data: [1] },
    { tick: 1920, kind: 'meta', type: 0x2f, data: [] },
  ]
  const data = Buffer.from(exportMidiSource(midiSourceFromEvents(events, { ppq: 960 }))).toString('base64')
  const before = await studioCommand(root, { op: 'import', name: 'ports.mid', data })
  const attempts = [], positions = new Map()
  const ui = await editor(t, root, before, positions, {
    studioCommand(path, request) {
      if (request.op === 'open' && request.edits?.length) attempts.push(request.edits.at(-1).duration)
      return studioCommand(path, request)
    },
  })
  ui.command('rhythm 1/8 straight')
  ui.press('\r', 'return')
  ui.press('i')
  ui.command('rhythm 1/16 straight')
  ui.press('i')
  ui.press('q', 'q'); await ui.done
  assert.deepEqual(attempts, [240])
  assert.equal(positions.get(before.id).tick, 240)
  const saved = await studioCommand(root, { op: 'open', id: before.id })
  assert.deepEqual(saved.tracks[0].notes.map(n => [n.tick, n.duration, n.port]), [[0, 240, 0]])
})

test('Enter refuses a dotted insertion over a later attack and keeps the cursor for valid inserts', async t => {
  const root = await mkdtemp(join(tmpdir(), 'studio-dotted-enter-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  const events = [
    { tick: 540, kind: 'channel', bytes: [0x92, 60, 73] },
    { tick: 960, kind: 'channel', bytes: [0x82, 60, 0] },
    { tick: 960, kind: 'meta', type: 0x2f, data: [] },
  ]
  const data = Buffer.from(exportMidiSource(midiSourceFromEvents(events, { ppq: 960 }))).toString('base64')
  const before = await studioCommand(root, { op: 'import', name: 'pickup.mid', data })
  const positions = new Map()
  const ui = await editor(t, root, before, positions)
  ui.command('rhythm 1/8 dotted')
  ui.press('\r', 'return')
  ui.press('', 'up')
  ui.press('\r', 'return')
  ui.press('q', 'q'); await ui.done

  const result = await studioCommand(root, { op: 'export', id: before.id, format: 'midi' })
  const performance = midiSourcePattern(importMidiSource(Buffer.from(result.data, 'base64')))
  assert.deepEqual(performance.notes.map(n => [n.start, n.duration, n.pitch]), [[0, 720, 61], [540, 420, 60]])
  assert.deepEqual(performance.diagnostics, [])
  assert.equal(positions.get(before.id).tick, 0)
})
