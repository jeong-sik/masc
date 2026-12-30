import assert from 'node:assert/strict'
import { mkdtemp, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { exportMidiSource, importMidiSource, meterEvent, midiSourceFromTracks, midiSourcePattern, tempoEvent } from '../midi-source.mjs'
import { studioCommand } from '../studio-command.mjs'
import { emptySheet, stringsFor, withSection } from '../studio-sheet.mjs'
import { applySourceEdits, fileSounds, performanceMidi, trackSoundAt } from '../studio-performance.mjs'
import { editBars, pageOf, scoreSong, writtenEnd } from '../studio-web/score-bars.mjs'
import { checkedDraft, fingering, inAnotherKey, keptNotation, scoreBody, sourceEditsFor, transformed } from '../studio-web/score-draft.mjs'
import { phraseOf, placed } from '../studio-web/note-edits.mjs'
import { stepTo, stepsAfterSave, takenIn } from '../studio-web/song-merge.mjs'

async function workspace(t) {
  const root = await mkdtemp(join(tmpdir(), 'masc-sheet-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  return command => studioCommand(root, command)
}

const draftOf = ({ tracks, parts, sheet }) => ({ tracks, parts, ...(sheet ? { sheet } : {}) })
const note = (id, tick, pitch, duration) => ({ id, tick, duration, pitch, velocity: 80 })
const measure = (startTick, endTick) => ({ startTick, endTick })
const chord = { tonic: 'F', scale: 'major', chord: 'Fmaj7' }
const dataOf = bytes => Buffer.from(bytes).toString('base64')
const pattern = bytes => midiSourcePattern(importMidiSource(bytes))
const read = async (run, id) => pattern(Buffer.from((await run({ op: 'export', id, format: 'midi' })).data, 'base64'))
const played = music => music.notes.map(n => [n.pitch, n.start, n.duration]).sort((a, b) => a[1] - b[1] || a[0] - b[0])
const save = async (run, song, draft) => run({ op: 'save', ...scoreBody(song, checkedDraft(song, draft)) })

test('a crescendo uses the time of each chord and keeps the exact velocities in the saved MIDI', async t => {
  const run = await workspace(t)
  const song = await run({ op: 'new', instrument: 'guitar', title: 'Dynamics' })
  const original = [note('last', 960, 64, 120), note('low', 240, 60, 120), note('first', 0, 64, 120), note('high', 240, 64, 120)]
  const shape = (from, to) => transformed(original, 'dynamics', { from, to }).map(([, edited]) => edited)
  const lead = { ...song.parts[0], notes: shape('ppp', 'fff') }
  const saved = await save(run, song, { tracks: [], parts: [lead] })
  const performance = await read(run, saved.id)
  assert.deepEqual(performance.notes.map(n => [n.start, n.velocity]), [[0, 15], [240, 43], [240, 43], [960, 127]])
  assert.deepEqual(shape('fff', 'ppp').map(n => n.velocity), [15, 99, 127, 99])
  assert.throws(() => transformed([original[1], original[3]], 'dynamics', { from: 'p', to: 'f' }))
  assert.throws(() => shape('unknown', 'mf'))
  assert.deepEqual(original.map(n => n.velocity), [80, 80, 80, 80])
})

test('a copied chord keeps each string at a different destination resolution and after reopening', async t => {
  const run = await workspace(t)
  const song = await run({ op: 'new', title: 'Paste', instrument: 'guitar' })
  const source = [note('upper', 480, 64, 240), note('lower', 480, 60, 480)]
  const phrase = phraseOf(source, 480, () => ({ start: 480, ticks: 480 }), new Map([['upper', 2], ['lower', 3]]), new Map())
  const copies = placed(phrase, song.ppq, song.ppq)
  const notes = copies.map(({ string, ...copy }, index) => ({ ...copy, id: 'copy-' + index }))
  const lead = { ...song.parts[0], notes }
  const positions = copies.map(({ string }, index) => ({ id: notes[index].id, string }))
  await save(run, song, fingering({ tracks: [], parts: [lead] }, lead, positions))
  const opened = await run({ op: 'open', id: song.id })
  const strings = stringsFor(opened.sheet, opened.parts[0])
  assert.deepEqual(opened.parts[0].notes.map(n => [n.tick, n.duration, n.pitch, strings.get(n.id)]),
    [[song.ppq, song.ppq, 60, 3], [song.ppq, song.ppq / 2, 64, 2]])
})

test('a silent bar and a string choice survive the library, a later Keeper save and a copy', async t => {
  const run = await workspace(t)
  const song = await run({ op: 'new', title: 'Study' })
  const bar = 4 * song.ppq, range = measure(0, bar)
  const lead = { ...song.parts[0], program: 27, notes: [note('held', 0, 64, bar)] }
  const bass = { id: 'bass', name: 'Bass', program: 33, channel: 1, notes: [note('root', 0, 40, bar)] }
  const draft = fingering({ tracks: [], parts: [lead, bass] }, lead, [{ id: 'held', string: 2 }])
  const sheet = withSection(draft.sheet, range, chord)
  const blank = editBars(song, { ...draft, sheet }, range, { kind: 'insert', count: 1, after: true })
  const inserted = await save(run, song, blank.draft)
  assert.equal(inserted.ticks, 2 * bar)
  assert.equal((await read(run, inserted.id)).ticks, 2 * bar)
  const fromKeeper = await run({ op: 'save', id: song.id, revision: inserted.revision, parts: [lead, { ...bass, pan: 44 }] })
  const copy = await run({ op: 'save-as', id: song.id, revision: fromKeeper.revision, title: 'Study 2' })
  const opened = await run({ op: 'open', id: copy.id })
  assert.equal(opened.parts[1].pan, 44)
  assert.equal(stringsFor(opened.sheet, opened.parts[0]).get('held'), 2)
  // The bar that was added is in the key of the bar before it, without its chord.
  const { tonic, scale } = chord
  assert.deepEqual(opened.sheet.sections, [{ ...range, ...chord }, { startTick: bar, endTick: 2 * bar, tonic, scale, chord: null }])
  assert.deepEqual(played(await read(run, copy.id)), [[40, 0, bar], [64, 0, bar]])
  const removed = await run({ op: 'save', id: copy.id, revision: copy.revision, parts: [{ ...lead, notes: [] }, bass] })
  assert.equal(stringsFor(removed.sheet, lead).size, 0)
  assert.deepEqual(removed.sheet.sections, opened.sheet.sections)
  await assert.rejects(save(run, song, draft), { studioCode: 'conflict' })
})

test('moving or stretching a pinned note cannot take a string from another note', () => {
  const first = note('one', 0, 64, 240), next = note('two', 480, 66, 240)
  const guitar = { id: 'g', program: 27, channel: 0, notes: [first, next] }
  const pins = guitar.notes.map(n => ({ id: n.id, string: 2 }))
  const song = fingering({ tracks: [], parts: [guitar] }, guitar, pins)
  const edit = notes => keptNotation({ ...song, parts: [{ ...guitar, notes }] })
  assert.throws(() => edit([{ ...first, duration: 481 }, next]))
  assert.throws(() => edit([first, { ...next, tick: 239 }]))
  assert.deepEqual(edit([first, { ...next, tick: 240 }]).sheet.staves[0].positions, pins)
  assert.deepEqual(edit([next]).sheet.staves[0].positions, [pins[1]])
  assert.deepEqual(edit([{ ...first, pitch: 58 }, next]).sheet.staves[0].positions, [pins[1]])
  assert.deepEqual(song.sheet.staves[0].positions, pins)
})

test('failed string, timing and section changes leave the same revision and sounding notes', async t => {
  const run = await workspace(t)
  const song = await run({ op: 'new', title: 'Atomic edits' })
  const lead = { ...song.parts[0], notes: [note('e', 0, 64, 480), note('g', 240, 67, 480)] }
  const valid = fingering({ tracks: [], parts: [lead] }, lead, [{ id: 'e', string: 1 }])
  assert.throws(() => fingering(valid, lead, [{ id: 'g', string: 1 }]))
  const staff = valid.sheet.staves[0]
  for (const patch of [
    { staves: [{ ...staff, positions: [{ id: 'e', string: 7 }] }] },
    { endTick: -1 }, { sections: [{ ...chord, ...measure(5, 4) }] },
    { sections: [{ ...chord, ...measure(0, 20) }, { ...chord, ...measure(10, 30) }] },
    { sections: [{ ...chord, ...measure(0, 20), scale: 'unknown' }] },
    { clock: { tempos: song.tempos, meters: song.meters, moves: [{ id: 'foreign', tick: 7 }] } },
  ]) {
    await assert.rejects(save(run, song, { ...valid, sheet: { ...valid.sheet, ...patch } }))
    assert.equal((await run({ op: 'revision', id: song.id })).revision, song.revision)
  }
  assert.deepEqual(played(await read(run, song.id)), [])
})

const midi = (tick, ...bytes) => ({ tick, kind: 'channel', bytes })
const meta = (tick, type, ...data) => ({ tick, kind: 'meta', type, data })
const smf = tracks => exportMidiSource(midiSourceFromTracks(tracks, { ppq: 120 }))
test('a zero-length attack on the final bar line is visible and survives deleting and duplicating the preceding bars', async t => {
  const run = await workspace(t)
  const hit = (tick, pitch) => [midi(tick, 0x99, pitch, 80), midi(tick, 0x89, pitch, 37)]
  const raw = smf([[...hit(0, 36), ...hit(480, 38), ...hit(960, 42), meta(960, 0x2f)]])
  const song = await run({ op: 'import', name: 'hits.mid', data: dataOf(raw) })
  const horizon = writtenEnd(song, draftOf(song))
  assert.deepEqual(pageOf(song, 960, horizon, 12).map(b => b.startTick), [0, 480, 960])
  const removed = editBars(song, draftOf(song), measure(0, 480), { kind: 'delete' })
  const saved = await save(run, song, removed.draft)
  const reopened = await run({ op: 'open', id: saved.id })
  assert.deepEqual(played(await read(run, saved.id)), [[38, 0, 0], [42, 480, 0]])
  const duplicate = editBars(reopened, draftOf(reopened), measure(0, 480), { kind: 'duplicate' })
  await save(run, reopened, duplicate.draft)
  const file = await read(run, saved.id)
  assert.deepEqual(played(file), [[38, 0, 0], [38, 480, 0], [42, 960, 0]])
  assert.deepEqual(file.events.filter(event => event.bytes?.[0] === 0x89).map(e => e.bytes[2]), [37, 37, 37])
  assert.deepEqual(file.diagnostics, [])
})

test('an inserted bar inherits the chosen side of a tempo and time signature boundary', async t => {
  const run = await workspace(t)
  const raw = smf([[
    meta(0, 0x58, 4, 2, 12, 8), meta(0, 0x51, 7, 161, 32),
    meta(480, 0x58, 3, 2, 36, 12), meta(480, 0x51, 6, 26, 128), meta(840, 0x2f),
  ]])
  for (const after of [true, false]) {
    const song = await run({ op: 'import', name: 'meter-side.mid', data: dataOf(raw) })
    const selected = after ? measure(0, 480) : measure(480, 840)
    const insert = editBars(song, draftOf(song), selected, { kind: 'insert', count: 1, after })
    const saved = await save(run, song, insert.draft)
    const sound = await read(run, saved.id)
    const signature = tick => sound.events.find(e => e.tick === tick && e.type === 0x58).data
    const tempo = tick => sound.events.map(tempoEvent).find(e => e?.tick === tick).value
    assert.deepEqual(signature(480), after ? [4, 2, 12, 8] : [3, 2, 36, 12])
    assert.equal(tempo(480), after ? 120 : 150)
    assert.deepEqual(signature(insert.end), [3, 2, 36, 12])
    assert.equal(tempo(insert.end), 150)
  }
})

test('undo after saving an inserted first bar restores the end of the last source note', async t => {
  const run = await workspace(t)
  const raw = smf([[midi(360, 0x90, 60, 80), midi(480, 0x80, 60, 0), meta(480, 0x2f)]])
  const song = await run({ op: 'import', name: 'one.mid', data: dataOf(raw) })
  const original = draftOf(song)
  const insert = editBars(song, original, measure(0, 480), { kind: 'insert', count: 1, after: false })
  const saved = await save(run, song, insert.draft)
  assert.equal(saved.ticks, 960)
  const restored = scoreSong(saved, original)
  assert.equal(writtenEnd(restored, original), 480)
  const again = await save(run, saved, original)
  assert.equal(again.ticks, 480)
  assert.deepEqual(played(await read(run, song.id)), [[60, 360, 120]])
})

test('a remote note added to the saved second bar cannot be merged onto an undone first bar', async t => {
  const run = await workspace(t)
  const first = await run({ op: 'new', title: 'Two editors' })
  const original = { ...draftOf(first), parts: [{ ...first.parts[0], notes: [note('a', 0, 60, 480)] }] }
  const song = await save(run, first, original)
  const inserted = editBars(song, original, measure(0, 3840), { kind: 'insert', count: 1, after: false }).draft
  const saved = await save(run, song, inserted)
  const file = draftOf(saved)
  const undo = stepsAfterSave({ past: [stepTo(original)], future: [] }, saved, original, file, inserted).past[0]()
  const remote = await save(run, saved, { ...file, parts: [{ ...file.parts[0],
    notes: [...file.parts[0].notes, note('b', 3840, 67, 480)] }] })
  assert.equal(takenIn(remote, file, undo, draftOf(remote)), undefined)
  assert.equal(undo.parts[0].notes[0].tick, 0)
  assert.deepEqual(played(await read(run, song.id)), [[60, 3840, 480], [67, 3840, 480]])
})

const clock = performance => performance.events.map(event => meterEvent(event) ?? tempoEvent(event)).filter(Boolean)
  .map(e => [e.tick, e.value ?? e.numerator + '/' + e.denominator]).sort((a, b) => a[0] - b[0])

test('insert across a held note and a change of meter, then delete and undo on the saved revision', async t => {
  const run = await workspace(t)
  const raw = smf([
    [meta(480, 0x58, 3, 2, 36, 8), meta(840, 0x51, 6, 26, 128), meta(1200, 0x2f)],
    [midi(360, 0x90, 62, 75), midi(600, 0x80, 62, 11), midi(840, 0xb0, 7, 76), midi(840, 0x90, 64, 84),
      midi(960, 0x80, 64, 9), meta(1200, 0x2f)],
  ])
  const song = await run({ op: 'import', name: 'meter.mid', data: dataOf(raw) })
  const part = { id: 'counter', name: 'Keys', channel: 1, notes: [note('a', 480, 59, 120)] }
  const first = song.tracks[0].notes[0]
  const held = fingering({ tracks: song.tracks, parts: [part] }, song.tracks[0], [{ id: first.id, string: 3 }])
  const before = { ...held, sheet: withSection(held.sheet, measure(0, 1200), chord) }
  const insert = editBars(song, before, measure(480, 840), { kind: 'insert', count: 1, after: false })
  const current = scoreSong(song, insert.draft)
  const preview = await performanceMidi(current, applySourceEdits(song.kind, song.midi, sourceEditsFor(song, insert.draft)), insert.draft.parts)
  const saved = await save(run, song, insert.draft)
  const opened = await run({ op: 'open', id: saved.id })
  const sound = await read(run, saved.id)
  assert.equal(sound.ticks, 1560)
  assert.deepEqual(played(sound), [[62, 360, 120], [59, 840, 120], [62, 840, 120], [64, 1200, 120]])
  assert.deepEqual(played(pattern(preview)), played(sound))
  assert.deepEqual(sound.events.find(e => e.tick === 960 && e.bytes?.[0] === 0x80).bytes, [0x80, 62, 11])
  assert.equal(sound.events.find(event => event.bytes?.[0] === 0xb0).tick, 1200)
  assert.deepEqual(clock(sound).filter(([tick]) => tick === 1200), [[1200, 150]])
  assert.equal(stringsFor(opened.sheet, opened.tracks[0]).size, 2)
  assert.deepEqual(opened.sheet.sections.map(s => [s.startTick, s.endTick]), [[0, 480], [480, 840], [840, 1560]])
  assert.equal(opened.sheet.sections[1].chord, null)
  assert.deepEqual(pageOf(opened, 840, writtenEnd(opened, draftOf(opened)), 8).map(b => b.startTick), [0, 480, 840, 1200])
  const shortened = editBars(opened, draftOf(opened), measure(840, 1200), { kind: 'delete' })
  const deleted = await save(run, opened, shortened.draft)
  assert.deepEqual(played(await read(run, song.id)), [[62, 360, 120], [64, 840, 120]])
  const undo = stepsAfterSave({ past: [stepTo(draftOf(opened))], future: [] }, deleted,
    draftOf(opened), draftOf(deleted), shortened.draft).past[0]()
  await save(run, deleted, undo)
  assert.deepEqual(played(await read(run, song.id)), played(sound))
  assert.equal((await run({ op: 'export', format: 'original', id: song.id })).data, dataOf(raw))
})

test('a bar splice preserves program, controller and attack order, and a copied note-on-zero release', async t => {
  const run = await workspace(t)
  const before = [[0xc0, 27], [0xb0, 7, 42], [0x90, 60, 85]]
  for (const messages of [before, before.toReversed()]) {
    const raw = smf([[...messages.map(bytes => midi(480, ...bytes)), midi(600, 0x90, 60, 0), meta(960, 0x2f)]])
    const song = await run({ op: 'import', name: 'order.mid', data: dataOf(raw) })
    const first = measure(0, 480)
    const removed = editBars(song, draftOf(song), first, { kind: 'delete' })
    const preview = (file, sheet) => trackSoundAt(fileSounds(file, sheet), { channel: 0 }, 0)
    const piano = { program: 0, level: 100, pan: 64 }, guitar = { program: 27, level: 42, pan: 64 }
    assert.deepEqual(preview(song, song.sheet), piano)
    assert.deepEqual(preview(song, removed.draft.sheet), guitar)
    const saved = await save(run, song, removed.draft)
    assert.deepEqual(preview(saved, saved.sheet), guitar)
    assert.deepEqual(preview(saved, song.sheet), piano)
    const at = (sound, tick) => sound.events.filter(e => e.kind === 'channel' && e.tick === tick).map(e => e.bytes)
    const played = await read(run, saved.id)
    assert.deepEqual(at(played, 0), messages)
    const doubled = editBars(saved, draftOf(saved), first, { kind: 'duplicate' })
    await save(run, saved, doubled.draft)
    const twice = await read(run, saved.id)
    assert.deepEqual(at(twice, 0), messages)
    assert.deepEqual(at(twice, 600), [[0x90, 60, 0]])
  }
})

test('undo restores a deleted source pair in place before a same-tick instrument change', async t => {
  const run = await workspace(t)
  const raw = smf([[midi(0, 0x90, 60, 90), midi(0, 0xc0, 27), midi(120, 0x80, 60, 42), meta(960, 0x2f)]])
  const song = await run({ op: 'import', name: 'restore.mid', data: dataOf(raw) })
  const file = draftOf(song), id = file.tracks[0].notes[0].id
  await assert.rejects(run({ op: 'save', id: song.id, revision: song.revision, edits: [{ kind: 'restore', id }] }))
  const removed = editBars(song, file, measure(0, 480), { kind: 'delete' }).draft
  const saved = await save(run, song, removed)
  assert.deepEqual(played(await read(run, saved.id)), [])
  const undo = stepsAfterSave({ past: [stepTo(file)], future: [] }, saved, file, draftOf(saved), removed).past[0]()
  await save(run, saved, undo)
  const events = await read(run, song.id)
  assert.deepEqual(events.events.filter(e => e.kind === 'channel').map(e => [e.tick, ...e.bytes]), [
    [0, 0x90, 60, 90], [0, 0xc0, 27], [120, 0x80, 60, 42],
  ])
})

test('identical conductor events cannot hide a deleted measure from another editor', async t => {
  const run = await workspace(t)
  const first = await run({ op: 'new', title: 'Shared time' })
  const original = { tracks: [], parts: [{ ...first.parts[0], notes: [note('b', 3840, 60, 480)] }] }
  const whole = editBars(first, original, measure(0, 7680), { kind: 'tempo', bpm: 100 }).draft
  const saved = await save(run, first, whole), file = draftOf(saved)
  const shorter = editBars(saved, file, measure(0, 3840), { kind: 'delete' }).draft
  const chord = { ...file, parts: [{ ...file.parts[0], notes: [...file.parts[0].notes, note('c', 3840, 67, 480)] }] }
  assert.deepEqual(shorter.sheet.clock, file.sheet.clock)
  assert.equal(takenIn(saved, file, shorter, chord), undefined)
  assert.equal(takenIn(saved, file, chord, shorter), undefined)
})

test('a remote mixer edit preserves an unsaved tie and its outer release on another MIDI track', async t => {
  const run = await workspace(t)
  const raw = smf([
    [midi(0, 0x90, 64, 83), midi(120, 0x80, 64, 10), midi(120, 0x90, 64, 80), meta(480, 0x2f)],
    [midi(240, 0x80, 64, 79), meta(480, 0x2f)],
  ])
  const song = await run({ op: 'import', name: 'tie.mid', data: dataOf(raw) })
  const file = draftOf(song), track = file.tracks[0], [first, next] = track.notes
  const tracks = [{ ...track, notes: [{ ...first, duration: 240, off: next.off, release: next.release }] }, ...file.tracks.slice(1)]
  const local = { tracks, parts: [], sourceTie: { tracks, edits: [{ kind: 'tie', id: first.id, nextId: next.id }] } }
  const saved = await run({ op: 'save', id: song.id, revision: song.revision, sounds: { [track.id]: { level: 75 } } })
  const merged = takenIn(saved, file, local, draftOf(saved))
  const twice = editBars(saved, merged, measure(0, 480), { kind: 'duplicate' }).draft
  const copy = await run({ op: 'save-as', title: 'Double', ...scoreBody(saved, checkedDraft(saved, twice)) })
  const duplicate = midiSourcePattern(copy.midi)
  assert.deepEqual(played(duplicate), [[64, 0, 240], [64, 480, 240]])
  assert.deepEqual(duplicate.notes.map(n => duplicate.events.find(e => e.id === n.off).bytes),
    [[0x80, 64, 79], [0x80, 64, 79]])
  const result = await save(run, saved, merged)
  assert.equal(result.tracks[0].sound.level, 75)
  const events = midiSourcePattern(result.midi)
  assert.deepEqual(played(events), [[64, 0, 240]])
  const end = events.events.find(e => e.id === events.notes[0].off)
  assert.deepEqual([end.track, end.bytes], [1, [0x80, 64, 79]])
  const joined = draftOf(result)
  const cut = editBars(result, joined, measure(0, 480), { kind: 'delete' }).draft
  const without = await save(run, result, cut)
  const undo = stepsAfterSave({ past: [stepTo(joined)], future: [] }, without, joined, draftOf(without), cut).past[0]()
  const restored = await save(run, without, undo)
  const after = midiSourcePattern(restored.midi)
  assert.deepEqual(played(after), played(events))
  assert.equal(after.notes[0].off, end.id)
  assert.deepEqual(after.events.find(e => e.id === end.id).bytes, end.bytes)
})

test('duplicate bars, change their meter, and set a tempo only over the selection', async t => {
  const run = await workspace(t)
  const song = await run({ op: 'new', title: 'Time' })
  const lead = { ...song.parts[0], notes: [note('e', 0, 64, 960), note('c', 3840, 60, 960)] }
  const original = { tracks: [], parts: [lead], sheet: withSection(emptySheet, measure(0, 3840), chord) }
  const duplicate = editBars(song, original, measure(0, 3840), { kind: 'duplicate' }).draft
  const meter = editBars(scoreSong(song, duplicate), duplicate, measure(3840, 7680), { kind: 'meter', numerator: 6, denominator: 8 }).draft
  const tempo = editBars(scoreSong(song, meter), meter, measure(3840, 6720), { kind: 'tempo', bpm: 96 }).draft
  const saved = await save(run, song, tempo)
  const sound = await read(run, song.id)
  assert.deepEqual(played(sound), [[64, 0, 960], [64, 3840, 960], [60, 6720, 960]])
  assert.equal(saved.tempos.findLast(row => row.tick <= 3840).bpm, 96)
  assert.equal(saved.tempos.findLast(row => row.tick <= 6720).bpm, 120)
  assert.equal(saved.meters.findLast(row => row.tick <= 3840).numerator, 6)
  assert.equal(saved.meters.findLast(row => row.tick <= 6720).numerator, 4)
  assert.deepEqual(saved.sheet.sections.map(s => [s.startTick, s.endTick]), [[0, 3840], [3840, 6720]])
  const other = { ...original, parts: [{ ...lead, name: 'changed' }] }
  assert.equal(takenIn(song, original, tempo, other), undefined)
  assert.deepEqual(takenIn(song, original, original, draftOf(saved)), draftOf(saved))
})

test('a new meter keeps the length of every note and only draws the bar lines again', async t => {
  const run = await workspace(t)
  const song = await run({ op: 'new', title: 'Waltz' })
  // Two full bars of quarters in 4/4, a bar of rest and one more note.
  const quarters = Array.from({ length: 8 }, (_, i) => note('q' + i, i * 960, 60 + i, 960))
  const lead = { ...song.parts[0], notes: [...quarters, note('after', 11520, 72, 1920)] }
  const draft = { tracks: [], parts: [lead] }
  const waltz = editBars(song, draft, measure(0, 11520), { kind: 'meter', numerator: 3, denominator: 4 })
  // Eight quarters need three bars of 3/4, and the empty bar stays one bar.
  assert.equal(waltz.end, 4 * 2880)
  const saved = await save(run, song, waltz.draft)
  assert.deepEqual(played(await read(run, song.id)),
    [...quarters.map(n => [n.pitch, n.tick, 960]), [72, 4 * 2880, 1920]])
  assert.deepEqual(saved.meters.map(m => [m.tick, m.numerator]), [[0, 3], [4 * 2880, 4]])
  const empty = editBars(song, { tracks: [], parts: [song.parts[0]] }, measure(0, 3840), { kind: 'meter', numerator: 3, denominator: 4 })
  assert.equal(empty.end, 2880)
})

test('a shorter meter keeps the chord and the tempo that begin over a rest', async t => {
  const run = await workspace(t)
  const song = await run({ op: 'new', title: 'Turnaround' })
  // Three beats of a note, and a chord over the rest on the fourth.
  const lead = { ...song.parts[0], notes: [note('a', 0, 64, 2880)] }
  const sheet = withSection(emptySheet, measure(2880, 3840), chord)
  const waltz = { kind: 'meter', numerator: 3, denominator: 4 }
  const { draft, end } = editBars(song, { tracks: [], parts: [lead], sheet }, measure(0, 3840), waltz)
  assert.equal(end, 2 * 2880)
  const saved = await save(run, song, draft)
  assert.deepEqual(saved.sheet.sections.map(s => [s.startTick, s.endTick, s.chord]), [[2880, 2 * 2880, chord.chord]])
  const slower = { ...song, tempos: [{ tick: 0, bpm: 120 }, { tick: 2880, bpm: 90 }] }
  const { clock } = editBars(slower, { tracks: [], parts: [lead] }, measure(0, 3840), waltz).draft.sheet
  assert.deepEqual(clock.tempos.filter(row => row.tick < 3840).map(row => [row.tick, Math.round(row.bpm)]), [[0, 120], [2880, 90]])
})

test('chosen bars move to another key on every pitched track with their section, leaving drums and other bars alone', async t => {
  const run = await workspace(t)
  const song = await run({ op: 'new', title: 'Keys' })
  const [first] = song.parts
  const staff = (id, name, channel, notes) => ({ ...first, id, name, channel, notes })
  // Both hands share a channel, and each moves onto a key that the other leaves.
  const parts = [staff(first.id, 'Right', 0, [note('c', 0, 60, 960), note('later', 3840, 60, 960)]),
    staff('left', 'Left', 0, [note('d', 0, 62, 960)]), staff('kit', 'Kit', 9, [note('kick', 0, 36, 240)])]
  const sheet = withSection(emptySheet, measure(0, 7680), { tonic: 'C', scale: 'major', chord: 'C/E' })
  const draft = inAnotherKey({ tracks: [], parts, sheet }, measure(0, 3840), 2, () => true)
  assert.deepEqual(draft.parts.map(p => p.notes.map(n => n.pitch)), [[62, 60], [64], [36]])
  assert.deepEqual(draft.sheet.sections.map(s => [s.startTick, s.endTick, s.tonic, s.chord]),
    [[0, 3840, 'D', 'D/F#'], [3840, 7680, 'C', 'C/E']])
  const minor = withSection(emptySheet, measure(0, 3840), { tonic: 'C', scale: 'minor', chord: 'Cm' })
  assert.equal(inAnotherKey({ tracks: [], parts, sheet: minor }, measure(0, 3840), 1, () => true).sheet.sections[0].chord, 'C#m')
})
