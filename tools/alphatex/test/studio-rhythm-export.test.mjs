import test from 'node:test'
import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { mkdtemp, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { editMidiSourceNotes, exportMidiSource, importMidiSource, midiSourceFromTracks, midiSourcePattern, orderMidiSourceExpression } from '../midi-source.mjs'
import { studioCommand } from '../studio-command.mjs'
import { rhythmTicks } from '../studio-web/piano-roll.mjs'
import { editOverlaps, stepOccupancy, tieTarget } from '../studio-web/note-edits.mjs'

async function workspace(t) {
  const root = await mkdtemp(join(tmpdir(), 'masc-studio-rhythm-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  return command => studioCommand(root, command)
}

const message = (tick, ...bytes) => ({ tick, kind: 'channel', bytes })
const meta = (tick, type, ...data) => ({ tick, kind: 'meta', type, data })
const bytesOf = tracks => Buffer.from(exportMidiSource(midiSourceFromTracks(tracks, { ppq: 960 })))
const readPerformance = bytes => midiSourcePattern(importMidiSource(bytes))

async function exported(run, id) {
  const result = await run({ op: 'export', id, format: 'midi' })
  return Buffer.from(result.data, 'base64')
}

test('a dotted entry, a rest, triplets and a tied Studio part survive save, reopen and MIDI import', async t => {
  const run = await workspace(t)
  const song = await run({ op: 'new', title: 'Rhythm' })
  const dotted = rhythmTicks(song.ppq, 8, 'dotted')
  const rest = rhythmTicks(song.ppq, 16, 'straight')
  const triplet = rhythmTicks(song.ppq, 8, 'triplet')
  assert.deepEqual([song.ppq, dotted, rest, triplet], [960, 720, 240, 320])
  const notes = [
    { id: 'a', tick: 0, pitch: 60, duration: dotted, velocity: 71 },
    ...[62, 64, 64].map((pitch, i) => ({
      id: 'triplet-' + i, tick: dotted + rest + i * triplet, pitch, duration: triplet, velocity: 80 + i,
    })),
  ]
  const first = notes[2]
  const played = { id: 'lead', channel: 8, notes }
  const next = tieTarget({ tracks: [], parts: [played] }, played, first)
  assert.equal(next, notes[3])
  const tied = notes.filter(note => note !== next).map(note => note === first
    ? { ...first, duration: first.duration + next.duration } : note)
  const part = { id: 'lead', name: 'Lead', channel: 8, notes: tied }
  await run({ op: 'save', id: song.id, revision: song.revision, parts: [part] })
  const reopened = await run({ op: 'open', id: song.id })
  assert.deepEqual(reopened.parts[0].notes, tied)
  const midi = await exported(run, song.id)
  const expected = [[60, 0, 720, 71], [62, 960, 320, 80], [64, 1280, 640, 81]]
  assert.deepEqual(readPerformance(midi).notes.map(n => [n.pitch, n.start, n.duration, n.velocity]), expected)
  const imported = await run({ op: 'import', name: 'rhythm.mid', data: midi.toString('base64') })
  assert.deepEqual(imported.tracks.flatMap(track => track.notes.map(n => [n.pitch, n.tick, n.duration, n.velocity])), expected)
})

for (const release of [[0x82, 60, 83], [0x92, 60, 0]]) {
  test('a source tie preserves the actual final release ' + release.join(',') + ' on another track', async t => {
    const run = await workspace(t)
    // At the join, two voices use the same track, channel, pitch and onset, on different MIDI ports.
    const raw = bytesOf([
      [meta(0, 0x21, 7), message(0, 0x92, 60, 79),
        message(240, 0x82, 60, 11), meta(240, 0x21, 8), message(240, 0x92, 60, 86),
        meta(240, 0x21, 7), message(240, 0x92, 60, 101),
        meta(480, 0x21, 8), message(480, 0x82, 60, 35), meta(480, 0x2f)],
      [meta(0, 0x21, 7), message(480, 0xb2, 11, 88), message(480, ...release),
        message(480, 0x92, 60, 65), message(720, 0x92, 60, 0), meta(720, 0x2f)],
    ])
    const song = await run({ op: 'import', name: 'ports.mid', data: raw.toString('base64') })
    const track = song.tracks.find(track => track.index === 0 && track.channel === 2)
    assert.deepEqual(track.ports.map(({ tick, port }) => [tick, port]), [[0, 7], [240, 8], [240, 7], [480, 8]])
    const first = track.notes.find(n => n.tick === 0)
    const otherPort = track.notes.find(n => n.velocity === 86)
    const second = track.notes.find(n => n.velocity === 101)
    assert.equal(tieTarget(song, track, first), second)
    const saveTie = nextId => run({ op: 'save', id: song.id, revision: song.revision,
      edits: [{ kind: 'tie', id: first.id, nextId }] })
    await assert.rejects(saveTie(otherPort.id))
    assert.equal((await run({ op: 'open', id: song.id })).revision, song.revision)
    await saveTie(second.id)
    const reopened = await run({ op: 'open', id: song.id })
    const joined = reopened.tracks.find(t => t.index === 0).notes.find(n => n.id === first.id)
    assert.deepEqual([joined.tick, joined.duration, joined.velocity], [0, 480, 79])
    const before = readPerformance(raw)
    const interiorRelease = before.notes.find(n => n.id === first.id).off
    const kept = before.events.filter(e => e.id !== interiorRelease && e.id !== second.id)
    const wire = e => [e.track, e.tick, e.port, e.kind, e.type, e.bytes ?? e.data]
    assert.deepEqual(readPerformance(await exported(run, song.id)).events.map(wire), kept.map(wire))
    assert.equal((await run({ op: 'export', id: song.id, format: 'original' })).data, raw.toString('base64'))
  })
}

test('a refused tie cannot swap a sibling track’s MIDI release or partially save the project', async t => {
  const run = await workspace(t)
  const raw = bytesOf([
    [message(0, 0x90, 60, 90), message(240, 0x80, 60, 21),
      message(240, 0x90, 60, 95), message(480, 0x80, 60, 22), meta(480, 0x2f)],
    [message(120, 0x90, 60, 84), message(360, 0x80, 60, 23), meta(480, 0x2f)],
  ])
  const song = await run({ op: 'import', name: 'overlap.mid', data: raw.toString('base64') })
  const [first, second] = song.tracks.find(track => track.index === 0).notes
  await assert.rejects(run({ op: 'save', id: song.id, revision: song.revision,
    edits: [{ kind: 'tie', id: first.id, nextId: second.id }] }))
  assert.equal((await run({ op: 'open', id: song.id })).revision, song.revision)
  assert.deepEqual(await exported(run, song.id), raw)
})

test('a note put right before another of its key ends before that one is struck', async t => {
  const run = await workspace(t)
  const strikes = [message(960, 0x91, 40, 90), message(1920, 0x81, 40, 64), message(1920, 0x91, 43, 90), message(2880, 0x81, 43, 64), meta(2880, 0x2f)]
  const song = await run({ op: 'import', name: 'bass.mid', data: bytesOf([strikes]).toString('base64') })
  const edits = [{ kind: 'insert', id: 'new:before', track: 0, channel: 1, tick: 0, duration: 960, pitch: 40, velocity: 80 }]
  await run({ op: 'save', id: song.id, revision: song.revision, parts: [], edits })
  // Most synthesizers end every note of a key at its release.
  const events = readPerformance(await exported(run, song.id)).events.filter(event => event.kind === 'channel' && event.bytes[1] === 40)
  assert.deepEqual(events.map(({ tick, bytes }) => [tick, bytes[0] & 0xf0]), [[0, 0x90], [960, 0x80], [960, 0x90], [1920, 0x80]])
})

test('a doubled line keeps every note through an edit, though its file strikes a key before releasing it', async t => {
  const run = await workspace(t)
  const twice = (tick, ...bytes) => [message(tick, ...bytes), message(tick, ...bytes)]
  const raw = bytesOf([[...twice(0, 0x90, 60, 90), ...twice(960, 0x90, 60, 90), ...twice(960, 0x80, 60, 0), ...twice(1920, 0x80, 60, 0), meta(1920, 0x2f)]])
  const song = await run({ op: 'import', name: 'doubled.mid', data: raw.toString('base64') })
  for (const { id } of song.tracks[0].notes) {
    const changed = await run({ ...song, op: 'open', edits: [{ kind: 'change', id, velocity: 50 }] })
    assert.deepEqual(changed.tracks[0].notes.map(n => [n.tick, n.duration, n.velocity]),
      song.tracks[0].notes.map(n => [n.tick, n.duration, n.id === id ? 50 : 90]))
  }
})

test('a note that ends where another starts fits beside an ordered expression at that tick', () => {
  const pedal = [0xb0, 64, 127]
  let source = importMidiSource(new Uint8Array(bytesOf([[message(960, 0x90, 60, 90), message(960, ...pedal), message(1920, 0x80, 60, 0),
    message(1920, 0x90, 67, 70), message(2880, 0x80, 67, 0), meta(2880, 0x2f)]])))
  const [strike, expression] = midiSourcePattern(source).events
  source = orderMidiSourceExpression(source, { id: expression.id, before: strike.id })
  source = editMidiSourceNotes(source, [{ kind: 'insert', id: 'new:before', track: 0, channel: 0, start: 0, duration: 960, pitch: 60, velocity: 80 }])
  const together = midiSourcePattern(source).events.filter(event => event.tick === 960).map(({ bytes }) => bytes)
  assert.deepEqual(together, [pedal, [0x80, 60, 0], [0x90, 60, 90]])
  const other = midiSourcePattern(source).notes.find(note => note.pitch === 67)
  assert.equal(midiSourcePattern(editMidiSourceNotes(source, [{ id: other.id, velocity: 99 }])).notes.find(note => note.id === other.id).velocity, 99)
})

test('a note goes wherever the page takes it, though others of its key ran together before', () => {
  const step = 120, key = { channel: 0, pitch: 60, velocity: 90 }, places = Array.from({ length: 9 * 6 }, (_, place) => [place % 9 * step, (1 + Math.floor(place / 9)) * step])
  const song = (...notes) => {
    const strikes = notes.map(([start]) => message(start * step, 0x90, 60, 90)), releases = notes.map(([, end]) => message(end * step, 0x80, 60, 0))
    const last = message(20 * step, 0x90, 72, 90)
    const events = [...strikes, ...releases].sort((a, b) => a.tick - b.tick)
    const source = importMidiSource(new Uint8Array(bytesOf([[...events, last, message(21 * step, 0x80, 72, 0), meta(21 * step, 0x2f)]])))
    return { source, tracks: [{ channel: 0, notes: midiSourcePattern(source).notes.map(note => ({ ...note, tick: note.start })) }], parts: [] }
  }
  const spans = notes => notes.map(({ start, duration, id }) => [id, start, duration]).sort()
  let taken = 0
  for (const notes of [[[2, 6], [4, 8]], [[2, 6], [2, 6]], [[2, 6], [2, 8]], [[2, 6], [4, 6]]]) {
    const { source, ...rest } = song(...notes), [track] = rest.tracks
    for (const note of track.notes) for (const [start, duration] of places) {
      if (editOverlaps(rest, track, [[note, { ...note, tick: start, duration }]])) continue
      taken += 1
      const edited = midiSourcePattern(editMidiSourceNotes(source, [{ id: note.id, start, duration }]))
      assert.deepEqual(spans(edited.notes), spans(track.notes.map(n => n === note ? { ...n, start, duration } : n)))
    }
  }
  assert.ok(taken > 0)
  // The second of two notes written one over the other.
  const { tracks: [twice], parts } = song([2, 6], [2, 6]), upper = twice.notes[1]
  assert.equal(editOverlaps({ tracks: [twice], parts }, twice, [[upper, { ...upper, tick: step }]]), undefined)
  // A note of no length ends where it starts, and so must not be touched, neither by a new note nor by what becomes of that.
  const { source, ...rest } = song([4, 4]), [track] = rest.tracks, other = { id: 'track-1-0', channel: 0, notes: [] }
  for (const [start, duration] of places) {
    const beside = { ...key, id: 'new:beside', port: 0, tick: start, duration }
    if (stepOccupancy(rest, track, beside).kind !== 'free') continue
    const put = editMidiSourceNotes(source, [{ kind: 'insert', id: beside.id, track: 0, start, duration, ...key }]), both = { ...track, notes: [...track.notes, beside] }
    for (const [tick, length] of places) {
      if (editOverlaps({ tracks: [both], parts }, both, [[beside, { ...beside, tick, duration: length }]])) continue
      editMidiSourceNotes(put, [{ id: beside.id, start: tick, duration: length }])
    }
  }
  const there = { ...key, port: 0, tick: 4 * step, duration: step }
  assert.notEqual(stepOccupancy({ tracks: [other, track], parts }, other, there).kind, 'free')
  assert.equal(stepOccupancy(rest, track, there).kind, 'free')
  // It can go to another place itself, and what touches it already can begin elsewhere.
  const { source: touching, ...beside } = song([1, 3], [5, 5]), [{ notes: [lasting, brief] }] = beside.tracks
  for (const [tick] of places) {
    if (editOverlaps(beside, beside.tracks[0], [[brief, { ...brief, tick }]])) continue
    editMidiSourceNotes(touching, [{ id: brief.id, start: tick }])
  }
  assert.ok(editOverlaps(beside, beside.tracks[0], [[brief, { ...brief, tick: lasting.tick + lasting.duration }]]))
  const { tracks: [joined] } = song([2, 4], [4, 4]), [first] = joined.notes
  assert.equal(editOverlaps({ tracks: [joined], parts }, joined, [[first, { ...first, tick: step, duration: 3 * step }]]), undefined)
})

test('a note that sounds on under later ones is in the way of a new one', () => {
  const at = (tick, until) => ({ id: 'n' + tick, pitch: 60, velocity: 90, tick, duration: until - tick })
  const part = { id: 'part', channel: 1, program: 32, notes: [at(1, 2), at(20, 21), at(30, 31), at(0, 8)] }, song = { tracks: [], parts: [part] }
  assert.ok(editOverlaps(song, part, [[undefined, at(5, 6)]]))
  assert.equal(editOverlaps(song, part, [[undefined, at(8, 9)]]), undefined)
})

test('moving across a long take respects sustained notes, silent attacks and other ports', () => {
  const hit = (tick, duration, pitch = 60) => ({ tick, duration, pitch, channel: 0, port: 0, velocity: 90 })
  const take = () => Array.from({ length: 512 }, (_, i) => hit(i * 120, 60, 72))
  const first = hit(0, 120), last = hit(60000, 120)
  const track = { notes: [first, ...take(), last] }
  const held = hit(240, 48000), silent = hit(49080, 0)
  const other = { notes: [held, ...take(), silent, { ...hit(50000, 480), port: 1 }] }
  const song = { tracks: [track, other], parts: [] }
  const move = (note, tick) => editOverlaps(song, track, [[note, { ...note, tick }]])
  assert.equal(move(first, 48000).other, held)
  assert.equal(move(first, 48240), undefined)
  assert.equal(move(last, 48960).other, silent)
  assert.equal(move(first, 50000), undefined)
  assert.equal(move(first, 60000).other, last)
  assert.equal(move(last, 0).other, first)
  // A group can take the other note out of the way in the very same edit.
  assert.equal(editOverlaps(song, track, [[first, { ...first, tick: last.tick }], [last, undefined]]), undefined)
  assert.equal(editOverlaps(song, track, [[undefined, hit(49080, 120)]]).other, silent)
  assert.equal(editOverlaps(song, track, [[last, { ...last, velocity: 42 }]]), undefined)
})

test('a named source insertion can join two imported notes in one save, while a duplicate ID cannot', async t => {
  const run = await workspace(t)
  const raw = bytesOf([[
    meta(0, 0x21, 7), message(0, 0x90, 60, 88), message(240, 0x80, 60, 12),
    message(480, 0x90, 60, 82), message(720, 0x80, 60, 99), meta(720, 0x2f),
  ]])
  const song = await run({ op: 'import', name: 'joined.mid', data: raw.toString('base64') })
  const [first, last] = song.tracks[0].notes
  const inserted = { kind: 'insert', id: 'new:' + randomUUID(), track: 0, channel: 0,
    pitch: 60, tick: 240, duration: 240, velocity: 70 }
  const save = edits => run({ op: 'save', id: song.id, revision: song.revision, edits })
  await assert.rejects(save([inserted, { ...inserted, pitch: 63 }]))
  assert.equal((await run({ op: 'open', id: song.id })).revision, song.revision)
  const edits = [inserted, { kind: 'tie', id: first.id, nextId: inserted.id },
    { kind: 'tie', id: first.id, nextId: last.id }]
  const preview = await run({ op: 'open', id: song.id, revision: song.revision, edits })
  assert.deepEqual(preview.tracks[0].notes.map(n => [n.id, n.port, n.tick, n.duration]), [[first.id, 7, 0, 720]])
  await save(edits)
  assert.deepEqual((await run({ op: 'open', id: song.id })).tracks[0].notes, preview.tracks[0].notes)
  const performance = readPerformance(await exported(run, song.id))
  assert.deepEqual(performance.events.filter(e => e.kind === 'channel').map(e => [e.tick, ...e.bytes]),
    [[0, 0x90, 60, 88], [720, 0x80, 60, 99]])
})

test('ties follow the notes as the edits before them left them', async t => {
  const run = await workspace(t)
  const raw = bytesOf([[
    message(0, 0x90, 60, 88), message(100, 0x90, 60, 70), message(480, 0x80, 60, 0), message(480, 0x90, 60, 82),
    message(700, 0x80, 60, 0), message(960, 0x80, 60, 0),
    message(1000, 0x90, 64, 88), message(1100, 0x80, 64, 0), message(1100, 0x90, 64, 88), message(1200, 0x80, 64, 0),
    meta(1200, 0x2f),
  ]])
  const song = await run({ op: 'import', name: 'ties.mid', data: raw.toString('base64') })
  const at = (pitch, tick) => song.tracks[0].notes.find(note => note.pitch === pitch && note.tick === tick).id
  const tie = (pitch, tick, next) => ({ kind: 'tie', id: at(pitch, tick), nextId: at(pitch, next) })
  const open = edits => run({ op: 'open', id: song.id, revision: song.revision, edits })
  // The note at tick 100 covers both notes of the first tie until it moves away.
  const away = { kind: 'change', id: at(60, 100), pitch: 62 }
  await assert.rejects(open([tie(60, 0, 480), away]), /overlapping/)
  const { tracks } = await open([away, tie(60, 0, 480), tie(64, 1000, 1100)])
  assert.deepEqual(tracks[0].notes.map(note => [note.tick, note.duration, note.pitch]).sort((a, b) => a[0] - b[0]),
    [[0, 960, 60], [100, 600, 62], [1000, 200, 64]])
})

test('an added part can use the same key as an independent source port', async t => {
  const run = await workspace(t)
  const data = bytesOf([[meta(0, 0x21, 7), message(0, 0x90, 52, 90), message(720, 0x80, 52, 0), meta(720, 0x2f)]])
  const song = await run({op: 'import', name: 'separate-port.mid', data: data.toString('base64')})
  await run({op: 'save', id: song.id, revision: song.revision, parts: [{
    id: 'bass', name: 'Bass', channel: 0, notes: [{pitch: 52, velocity: 80, tick: 240, duration: 320}],
  }]})
  const notes = readPerformance(await exported(run, song.id)).notes
  assert.deepEqual(notes.map(n => [n.port, n.start, n.duration]).sort((a, b) => a[0] - b[0]), [[0, 240, 320], [7, 0, 720]])
})
