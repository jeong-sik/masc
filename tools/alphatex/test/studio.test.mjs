import test from 'node:test'
import assert from 'node:assert/strict'
import { mkdtemp, readFile, rm, symlink, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import * as alphaTab from '@coderline/alphatab'
import { readScore } from '../score-reader.mjs'
import { exportMidiSource, importMidiSource, midiSourceFromEvents, midiSourceFromTracks, midiSourcePattern } from '../midi-source.mjs'
import { newProject } from '../sequencer-project.mjs'
import { studioCommand } from '../studio-command.mjs'
import { applySourceEdits, fileSounds, newPartSound, partSoundAt, performanceMidi, trackSoundAt } from '../studio-performance.mjs'
import { takenIn } from '../studio-web/song-merge.mjs'

async function setup(t) {
  const root = await mkdtemp(join(tmpdir(), 'masc-studio-test-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  return { root, run: request => studioCommand(root, request) }
}
const lead = { id: 'lead', name: 'Lead', channel: 8, program: 12, notes: [{ tick: 0, duration: 240, pitch: 60, velocity: 70 }] }
const trackNames = performance => performance.events
  .filter(event => event.kind === 'meta' && event.type === 3)
  .map(event => [event.track, event.tick, Buffer.from(event.data).toString('utf8')])
const source = () => Buffer.from(exportMidiSource(midiSourceFromEvents([
  { kind: 'meta', tick: 0, type: 3, data: [...Buffer.from('Named source')] },
  { kind: 'channel', tick: 0, bytes: [0x90, 67, 100] },
  { kind: 'channel', tick: 240, bytes: [0x80, 67, 12] },
  { kind: 'meta', tick: 240, type: 0x2f, data: [] },
], { ppq: 480 })))

test('GP7 import retains the score and adds a playable part without changing the original', async t => {
  const { root, run } = await setup(t)
  const { score } = readScore(String.raw`\title "Band"
\tempo 80 \track "리듬 기타" \ro :4 0.6 r r r | \tempo 120 \rc 2 0.6 r r r |
\track "Bass" :4 3.3 r r r | 5.3 r r r`)
  const data = Buffer.from(new alphaTab.exporter.Gp7Exporter().export(score)).toString('base64')
  const work = await run({ op: 'import', data, name: 'bass.gp' })
  assert.equal(work.tracks.length, score.tracks.length)
  assert.deepEqual(work.bars.map(bar => bar.index), [0, 1, 0, 1])
  assert.deepEqual(work.tracks.map(track => track.name), ['리듬 기타', 'Bass'])
  assert.ok(work.tempos.some(event => event.bpm === 120) && work.tempos.some(event => event.bpm === 80))
  assert.ok(work.tracks[0].notes.length)
  const update = await run({ op: 'save', id: work.id, revision: work.revision, parts: [lead] })
  const reopen = await run({ op: 'open', id: work.id })
  assert.deepEqual(reopen.parts, update.parts)
  assert.equal((await run({ op: 'export', id: work.id, format: 'original' })).data, data)
  // Export leaves the stored backing unchanged, including projects whose names live in score metadata.
  const backingPath = join(root, 'studio-' + work.id, 'backing.mid')
  const backingBytes = await readFile(backingPath)
  const backing = midiSourcePattern(importMidiSource(backingBytes))
  const names = [[0, 0, '리듬 기타'], [1, 0, 'Bass'], [2, 0, 'Lead']]
  const full = await run({ op: 'export', id: reopen.id, format: 'midi' })
  const mix = midiSourcePattern(importMidiSource(Buffer.from(full.data, 'base64')))
  assert.deepEqual(trackNames(mix), names)
  const noteEvents = notes => notes.map(n => [n.track, n.start, n.duration, n.channel, n.pitch, n.velocity])
  assert.deepEqual(noteEvents(mix.notes.filter(n => n.track < 2)), noteEvents(backing.notes))
  assert.deepEqual(noteEvents(mix.notes.filter(n => n.track === 2)), [[2, 0, 240, 8, 60, 70]])
  assert.deepEqual(await readFile(backingPath), backingBytes)
  const solo = await run({ op: 'export', id: work.id, format: 'midi', audibleTracks: [lead.id] })
  const performance = midiSourcePattern(importMidiSource(Buffer.from(solo.data, 'base64')))
  assert.deepEqual(trackNames(performance), names)
  assert.deepEqual(performance.notes.map(note => [note.pitch, note.start, note.duration]), [[60, 0, 240]])
  assert.ok(performance.events.some(event => event.type === 0x58))
})

test('MIDI edits, stale save, historical save-as and independent source bytes', async t => {
  const { run } = await setup(t)
  const data = source().toString('base64')
  const work = await run({ op: 'import', name: 'test.mid', data })
  assert.equal(work.tracks[0].name, 'Named source')
  assert.equal((await run({ op: 'export', id: work.id, format: 'midi' })).data, data)
  const id = work.tracks[0].notes[0].id
  const insert = { kind: 'insert', track: 0, channel: 0, tick: 245, duration: 60, pitch: 72, velocity: 42 }
  const preview = await run({ op: 'open', id: work.id, revision: work.revision, edits: [insert] })
  const insertedId = preview.tracks[0].notes.find(note => note.pitch === 72).id
  const edits = [insert, { kind: 'change', id: insertedId, pitch: 75 }, { kind: 'remove', id: insertedId },
    { kind: 'change', id, tick: 40 }, { kind: 'change', id, pitch: 68 }]
  const saved = await run({ op: 'save', id: work.id, revision: work.revision, parts: [lead], edits })
  assert.equal(saved.tracks[0].notes[0].pitch, 68)
  assert.equal(saved.tracks[0].notes[0].tick, 40)
  await assert.rejects(run({ op: 'save', id: work.id, revision: work.revision, parts: [] }), { studioCode: 'conflict' })
  const fork = await run({ op: 'save-as', id: work.id, revision: work.revision, title: 'Earlier take', parts: [] })
  assert.equal(fork.tracks[0].notes[0].pitch, 67)
  assert.notEqual(fork.id, work.id)
  const result = await run({ op: 'export', id: work.id, format: 'midi' })
  const perf = midiSourcePattern(importMidiSource(Buffer.from(result.data, 'base64')))
  assert.deepEqual(trackNames(perf), [[0, 0, 'Named source'], [1, 0, 'Lead']])
  assert.deepEqual(perf.notes.map(note => note.pitch).sort(), [60,68])
  assert.equal((await run({ op: 'export', id: work.id, format: 'original' })).data, data)
})

// Studio's page makes the sound itself from what `open` returned.
const played = async (song, { parts = song.parts, edits = [], audibleTracks, sounds }) => midiSourcePattern(importMidiSource(
  await performanceMidi(song, applySourceEdits(song.kind, song.midi, edits), parts, audibleTracks, sounds)))
// How hard a key is let go is not heard.
const sounding = performance => performance.events.filter(event => event.kind === 'channel' || [0x51, 0x58].includes(event.type))
  .map(event => [event.tick, ...(event.bytes?.[0] >> 4 === 8 ? event.bytes.slice(0, 2) : event.bytes ?? event.data)])

test('the page plays the unsaved edits, parts and mix that the host would export', async t => {
  const { root, run } = await setup(t)
  const { score } = readScore(String.raw`\tempo 90 \track "Guitar" :4 0.6 r r r \track "Bass" :4 3.3 r r r`)
  const gp = Buffer.from(new alphaTab.exporter.Gp7Exporter().export(score)).toString('base64')
  await writeFile(join(root, 'phrase.json'), JSON.stringify({ ...newProject(), tracks: [
    { ...newProject().tracks[0], program: 33, level: 71, pan: 20, notes: [{ id: 'n', pitch: 40, start: 0, duration: 480, velocity: 90 }] },
    { ...newProject().tracks[0], id: 'keys', channel: 3, level: 55, muted: true },
  ] }))
  const imported = await run({ op: 'import', name: 'test.mid', data: source().toString('base64') })
  const songs = [
    [await run({ op: 'import', name: 'band.gp', data: gp }), []],
    [imported, [{ kind: 'insert', id: 'new:a', track: 0, channel: 0, tick: 300, duration: 60, pitch: 72, velocity: 42 },
      { kind: 'change', id: imported.tracks[0].notes[0].id, pitch: 65 }]],
    [await run({ op: 'open', id: 'native-' + Buffer.from('phrase.json').toString('base64url') }), []],
  ]
  for (const [song, edits] of songs) {
    const parts = [...song.parts, { ...lead, level: 90, pan: 30 }]
    for (const audibleTracks of [undefined, [lead.id], [...song.tracks, ...song.parts].slice(0, 1).map(track => track.id)]) {
      const request = { op: 'export', format: 'midi', id: song.id, parts, edits, audibleTracks }
      const host = midiSourcePattern(importMidiSource(Buffer.from((await run(request)).data, 'base64')))
      const page = await played(song, request)
      assert.deepEqual(sounding(page), sounding(host), song.kind + ' ' + audibleTracks)
      assert.equal(page.ticks, host.ticks)
      assert.ok(audibleTracks?.length !== 1 || page.notes.length)
    }
  }
})

test('every melodic track of a large score plays its own instrument', async t => {
  const { run } = await setup(t)
  const programs = [24, 25, 26, 27, 28, 29, 30, 33, 34, 35, 36, 37]
  const { score } = readScore(programs.map((program, index) => `\\track "T${index}" \\instrument ${program} :4 3.3 r r r`).join(' '))
  const data = Buffer.from(new alphaTab.exporter.Gp7Exporter().export(score)).toString('base64')
  const song = await run({ op: 'import', name: 'large.gp', data })
  const exported = await run({ op: 'export', id: song.id, format: 'midi' })
  const host = midiSourcePattern(importMidiSource(Buffer.from(exported.data, 'base64')))
  const page = await played(song, { audibleTracks: song.tracks.slice(1).map(track => track.id) })
  const route = event => event.port * 16 + (event.bytes[0] & 15)
  for (const [performance, tracks] of [[host, programs.map((_, index) => index)], [page, programs.map((_, index) => index).slice(1)]]) {
    assert.deepEqual(performance.notes.map(note => note.track), tracks)
    for (const { track, port, channel } of performance.notes) {
      const heard = performance.events.filter(event => event.bytes?.[0] >> 4 === 0xc && route(event) === port * 16 + channel)
      assert.deepEqual(new Set(heard.map(event => event.bytes[1])), new Set([programs[track]]), 'track ' + track)
    }
  }
})

const on = (tick, ...bytes) => ({ tick, kind: 'channel', bytes })
const note = (tick, channel, pitch) => [on(tick, 0x90 | channel, pitch, 90), on(tick + 240, 0x80 | channel, pitch, 0)]
const exclusive = (tick, status, ...data) => ({ tick, kind: 'sysex', status, data })
// The message many files start with. It returns every channel to the piano, its volume and its pan.
const generalMidi = [0x7e, 0x7f, 9, 1, 0xf7]
// Each note with the instrument, volume and pan of its channel when it starts.
const heard = performance => performance.notes.map(({ id, port, channel, pitch }) => {
  const earlier = performance.events.slice(0, performance.events.findIndex(event => event.id === id))
  const before = earlier.slice(earlier.findLastIndex(event => event.kind === 'sysex' && event.data.at(-1) === 0xf7) + 1)
    .filter(event => event.kind === 'channel' && event.port === port && (event.bytes[0] & 15) === channel).map(event => event.bytes)
  const control = number => before.findLast(([status, controller]) => status >> 4 === 0xb && controller === number)?.[2]
  return [pitch, channel === 9 ? 'drums' : 'keys', before.findLast(([status]) => status >> 4 === 0xc)?.[1], control(7), control(10)]
}).sort((a, b) => a[0] - b[0])

test('the sound set for a track is heard on that track alone, and stays with the project', async t => {
  const { run } = await setup(t)
  const end = { tick: 960, kind: 'meta', type: 0x2f, data: [] }
  // The first track plays nothing and sets the channels. Two tracks share channel 1, two the drums.
  // The last has instruments of its own and no notes yet.
  const data = Buffer.from(exportMidiSource(midiSourceFromTracks([
    [on(0, 0xc0, 48), on(0, 0xb0, 7, 80), on(0, 0xb0, 10, 40), on(0, 0xc9, 8), on(480, 0xb0, 7, 120), end],
    [...note(0, 0, 60), ...note(480, 0, 62), end], [...note(0, 0, 72), end],
    [...note(0, 9, 36), end], [...note(0, 9, 38), end], [...note(0, 3, 50), end], [on(10, 0xc5, 27), on(480, 0xc5, 30), end],
  ], { ppq: 480 }))).toString('base64')
  const song = await run({ op: 'import', name: 'band.mid', data })
  assert.deepEqual(song.tracks.filter(track => track.notes.length).map(track => track.program), [48, 48, 8, 8, undefined])
  assert.equal(song.tracks.at(-1).program, 27)
  const sounds = { 'track-1-0': { program: 33, level: 50, pan: 84 }, 'track-4-9': { level: 25 }, 'track-5-3': { pan: 0 } }
  const overlay = { id: 'clap', name: 'Clap', channel: 9, level: 30, notes: [{ tick: 0, duration: 240, pitch: 39, velocity: 90 }] }
  const expected = [[36, 'drums', 8, undefined, undefined], [38, 'drums', 8, 25, undefined], [39, 'drums', 8, 30, undefined],
    [50, 'keys', undefined, undefined, 0], [60, 'keys', 33, 40, 60], [62, 'keys', 33, 60, 60], [72, 'keys', 48, 80, 40]]
  assert.deepEqual(heard(await played(song, { sounds, parts: [overlay] })), expected)
  // A key pressed in the editor sounds as the song does there.
  const opened = JSON.parse(JSON.stringify(song))
  Object.defineProperty(opened, 'midi', { get: () => assert.fail('Preview parsed the entire MIDI again') })
  const file = fileSounds(opened, opened.sheet), values = ({ program, level, pan }) => [program, level, pan]
  const pressed = [...song.tracks.flatMap(track => track.notes.map(note => [note.pitch, trackSoundAt(file, note, note.tick, sounds[track.id])])),
    ...overlay.notes.map(note => [note.pitch, partSoundAt(file, overlay, note.tick)])].sort((a, b) => a[0] - b[0])
  assert.deepEqual(pressed.map(([pitch, sound]) => [pitch, ...values(sound)]),
    expected.map(([pitch, , program = 0, level = 100, pan = 64]) => [pitch, program, level, pan]))

  const saved = await run({ op: 'save', id: song.id, revision: song.revision, parts: [overlay], sounds })
  const copy = await run({ op: 'save-as', id: song.id, revision: saved.revision, title: 'Copy' })
  // A later save of the parts alone, as the terminal and a Keeper make, leaves the sounds.
  await run({ op: 'save', id: song.id, revision: saved.revision, parts: [overlay] })
  for (const { id } of [song, copy]) {
    const project = await run({ op: 'open', id })
    assert.deepEqual(Object.fromEntries(project.tracks.filter(track => track.sound).map(track => [track.id, track.sound])), sounds)
    const file = await run({ op: 'export', id, format: 'midi' })
    assert.deepEqual(heard(midiSourcePattern(importMidiSource(Buffer.from(file.data, 'base64')))), expected)
  }
  await assert.rejects(run({ op: 'open', id: song.id, sounds: { 'track-9-0': { level: 50 } } }), /Choose a track of the project/)
  await assert.rejects(run({ op: 'open', id: song.id, sounds: { 'track-1-0': { level: 128 } } }), /Invalid channel volume/)
})

test('the sounds chosen for tracks and parts come back after a reset in the file', async t => {
  const { run } = await setup(t)
  const end = { tick: 960, kind: 'meta', type: 0x2f, data: [] }
  const bass = [on(0, 0xc0, 48), on(0, 0xb0, 7, 80), ...note(0, 0, 40), ...note(600, 0, 41)], keys = [...note(0, 3, 60), ...note(600, 3, 61)]
  const again = [exclusive(480, 0xf0, 0x7e, 0x7f), exclusive(500, 0xf7, 9, 1, 0xf7)]
  const byTick = (a, b) => a.tick - b.tick
  const files = [
    [[exclusive(0, 0xf0, ...generalMidi), ...[...bass, ...keys, ...again].sort(byTick), end]],
    [[exclusive(0, 0xf0, ...generalMidi), ...again, end], [...bass, end], [...keys, end]],
    [[...bass, end], [...keys, end], [exclusive(0, 0xf0, ...generalMidi), ...again, end]],
  ]
  const lead = { id: 'lead', name: 'Lead', channel: 8, program: 12, level: 30, notes: [0, 600].map(tick => ({ tick, duration: 240, pitch: 72 + tick / 600, velocity: 90 })) }
  for (const tracks of files) {
    const song = await run({ op: 'import', name: 'reset.mid', data: Buffer.from(exportMidiSource(midiSourceFromTracks(tracks, { ppq: 480 }))).toString('base64') })
    const idOf = channel => song.tracks.find(track => track.notes[0]?.channel === channel).id
    const performance = await played(song, { sounds: { [idOf(0)]: { program: 56, level: 50 }, [idOf(3)]: { pan: 20 } }, parts: [lead] })
    assert.deepEqual(heard(performance), [[40, 'keys', 56, 40, undefined], [41, 'keys', 56, 40, undefined],
      [60, 'keys', undefined, undefined, 20], [61, 'keys', undefined, undefined, 20], [72, 'keys', 12, 30, undefined], [73, 'keys', 12, 30, undefined]])
    assert.equal(performance.ticks, 960)
  }
})

test('a song that uses every channel takes more parts, each with its own instrument', async t => {
  const { run } = await setup(t)
  const melodic = [0, 1, 2, 3, 4, 5, 6, 7, 8, 10, 11, 12, 13, 14, 15]
  const data = Buffer.from(exportMidiSource(midiSourceFromTracks(melodic.map(channel =>
    [on(0, 0xc0 | channel, channel), ...note(0, channel, 40 + channel), { tick: 960, kind: 'meta', type: 0x2f, data: [] }]), { ppq: 480 }))).toString('base64')
  const song = await run({ op: 'import', name: 'full.mid', data })
  const parts = []
  for (const [id, drums, program, pitch] of [['bass', false, 33, 40], ['guitar', false, 29, 40], ['kit', true, 0, 36], ['second kit', true, 8, 36]]) {
    parts.push({ id, name: id, ...newPartSound({ tracks: song.tracks, parts }, drums, program), notes: [{ tick: 0, duration: 240, pitch, velocity: 90 }] })
  }
  const saved = await run({ op: 'save', id: song.id, revision: song.revision, parts })
  const all = heard(await played(saved, {})).map(([pitch, kind, program]) => [pitch, kind, program])
  assert.deepEqual(all, [[36, 'drums', 0], [36, 'drums', 8], [40, 'keys', 0], [40, 'keys', 33], [40, 'keys', 29],
    ...melodic.slice(1).map(channel => [40 + channel, 'keys', channel])])
})

test('a MIDI file of the library keeps a track sound only as a Studio project', async t => {
  const { root, run } = await setup(t)
  await writeFile(join(root, 'song.json'), JSON.stringify(importMidiSource(source(), { name: 'song.mid' })))
  const { projects: [{ id }] } = await run({ op: 'list' })
  const { revision } = await run({ op: 'open', id }), sounds = { 'track-0-0': { program: 40 } }
  await assert.rejects(run({ op: 'save', id, revision, sounds }), /Save as a Studio project/)
  const project = await run({ op: 'save-as', id, revision, title: 'Violin', sounds })
  assert.deepEqual((await run({ op: 'open', id: project.id })).tracks[0].sound, { program: 40 })
})

test('edits of different notes are one change, so notes can trade places on one key', async t => {
  const { run } = await setup(t)
  // Moved alone, the longer note would cover the other one on its key.
  const notes = [[0, 960, 100], [1440, 1680, 60]]
  const data = Buffer.from(exportMidiSource(midiSourceFromEvents([...notes.flatMap(([start, end, velocity]) => [
    { kind: 'channel', tick: start, bytes: [0x90, 60, velocity] }, { kind: 'channel', tick: end, bytes: [0x80, 60, 0] }]),
  { kind: 'meta', tick: 1680, type: 0x2f, data: [] }], { ppq: 480 }))).toString('base64')
  const song = await run({ op: 'import', name: 'trade.mid', data })
  const [first, second] = song.tracks[0].notes
  const saved = await run({ op: 'save', id: song.id, revision: song.revision, parts: [], edits: [
    { kind: 'change', id: first.id, tick: 1440 }, { kind: 'change', id: second.id, tick: 0 },
  ] })
  assert.deepEqual(saved.tracks[0].notes.map(note => [note.tick, note.duration, note.velocity]), [[0, 240, 60], [1440, 960, 100]])
})

test('notes that move together after a tie are one change', () => {
  const events = [0, 240, 480, 720].flatMap(tick => note(tick, 0, 40)).sort((x, y) => x.tick - y.tick)
  const line = midiSourceFromEvents([...events, { tick: 960, kind: 'meta', type: 0x2f, data: [] }], { ppq: 480 })
  const [first, second, third, fourth] = midiSourcePattern(line).notes.map(({ id }) => id)
  // The first note comes to lie in the place that the tied one leaves.
  const edits = [{ kind: 'tie', id: second, nextId: third }, { kind: 'change', id: first, tick: 480 },
    { kind: 'change', id: second, tick: 720 }, { kind: 'change', id: fourth, tick: 1200 }]
  assert.deepEqual(midiSourcePattern(applySourceEdits('midi', line, edits)).notes.map(({ start, duration }) => [start, duration]),
    [[480, 240], [720, 480], [1200, 240]])
})

test('native phrases retain stored sound and edit through the common revisioned file', async t => {
  const { root, run } = await setup(t)
  const project = { ...newProject(), sound: { kind: 'soundfont' } }
  const path = join(root, 'my-phrase.json')
  await writeFile(path, JSON.stringify(project))
  await symlink(path, join(root, 'outside.json'))
  const { projects } = await run({ op: 'list' })
  assert.equal(projects.length, 1)
  const work = await run({ op: 'open', id: projects[0].id })
  work.parts[0].notes.push(lead.notes[0])
  const extra = { id: 'studio-bass', name: 'Bass', channel: 8, notes: [] }
  const updated = await run({ op: 'save', id: work.id, revision: work.revision, parts: [...work.parts, extra] })
  assert.equal(updated.parts.at(-1).id, extra.id)
  const fork = await run({ op: 'save-as', id: work.id, revision: work.revision, title: 'Original phrase', parts: work.parts })
  assert.equal(fork.parts.length, 1)
  const saved = JSON.parse(await readFile(path))
  assert.equal(saved.tracks[0].notes[0].start, 0)
  assert.deepEqual(saved.sound, project.sound)
  await assert.rejects(run({ op: 'open', id: 'native-' + Buffer.from('outside.json').toString('base64url') }))
  await assert.rejects(run({ op: 'open', id: 'native-' + Buffer.from('../other.json').toString('base64url') }))
})

test('a volume taken back by undo is gone from a phrase file, and one a Keeper sets meanwhile stays', async t => {
  const { root, run } = await setup(t)
  await writeFile(join(root, 'phrase.json'), JSON.stringify(newProject()))
  const work = await run({ op: 'open', id: 'native-' + Buffer.from('phrase.json').toString('base64url') })
  // The page keeps a part as it added it. The file writes down every value.
  const bass = { id: 'bass', name: 'Bass', channel: 8, program: 33, notes: [] }, mine = { tracks: [], parts: [...work.parts, bass] }
  const softer = await run({ op: 'save', id: work.id, revision: work.revision, parts: [...work.parts, { ...bass, level: 70 }] })
  const { parts } = await run({ op: 'save', id: work.id, revision: softer.revision, parts: mine.parts })
  assert.equal(parts.at(-1).level, 100)
  const theirs = { tracks: [], parts: parts.with(-1, { ...parts.at(-1), level: 40 }) }
  assert.equal(takenIn(work, { tracks: [], parts }, mine, theirs), theirs)
})

test('native phrase save and reopen preserve accepted IDs in the part namespace', async t => {
  const { root, run } = await setup(t)
  await writeFile(join(root, 'phrase.json'), JSON.stringify(newProject()))
  const { projects: [{ id }] } = await run({ op: 'list' })
  const opened = await run({ op: 'open', id })
  const added = ['part:keys', 'part:track-extra', 'part:part:track-extra']
    .map((id, index) => ({ id, name: id, channel: 8 + index, notes: [] }))
  const parts = [...opened.parts, ...added]
  const saved = await run({ op: 'save', id, revision: opened.revision, parts })
  const reopened = await run({ op: 'open', id })
  assert.equal(reopened.revision, saved.revision)
  assert.deepEqual(saved.parts.map(part => part.id), parts.map(part => part.id))
  assert.deepEqual(reopened.parts, saved.parts)
})

test('one concurrent editor wins and added notes cannot invalidate MIDI channel/key ownership', async t => {
  const { run } = await setup(t)
  const work = await run({ op: 'import', name: 'test.mid', data: source().toString('base64') })
  const base = { op: 'save', id: work.id, revision: work.revision }
  await assert.rejects(run({ ...base, parts: [{ ...lead, program: undefined, channel: 0, notes: [{ tick: 0, duration: 4, pitch: 67, velocity: 75 }] }] }), /Overlapping notes/)
  const saves = await Promise.allSettled([run({ ...base, parts: [lead] }), run({ ...base, parts: [] })])
  assert.equal(saves.filter(result => result.status === 'fulfilled').length, 1)
  assert.equal(saves.find(result => result.status === 'rejected').reason.studioCode, 'conflict')
})

test('an editor that has a song open can ask which save is the latest', async t => {
  const { root, run } = await setup(t)
  await writeFile(join(root, 'phrase.json'), JSON.stringify(newProject()))
  const { projects: [native] } = await run({ op: 'list' })
  const work = await run({ op: 'import', name: 'test.mid', data: source().toString('base64') })
  for (const { id } of [work, native]) {
    const { revision, parts } = await run({ op: 'open', id })
    assert.deepEqual(await run({ op: 'revision', id }), { revision })
    const saved = await run({ op: 'save', id, revision, parts: [...parts, { ...lead, notes: [] }] })
    assert.notEqual(saved.revision, revision)
    assert.deepEqual(await run({ op: 'revision', id }), { revision: saved.revision })
  }
})

test('muting the longest added part preserves the full performance clock for an A/B loop', async t => {
  const { run } = await setup(t)
  const song = await run({ op: 'import', name: 'tempo.mid', data: source().toString('base64') })
  const part = { ...lead, notes: [{ tick: 960, duration: 240, pitch: 56, velocity: 80 }] }
  const exportFor = async ids => {
    const file = await run({ op: 'export', format: 'midi', id: song.id, parts: [part], audibleTracks: ids })
    return midiSourcePattern(importMidiSource(Buffer.from(file.data, 'base64')))
  }
  const onlyBacking = await exportFor(song.tracks.map(track => track.id))
  const silence = await exportFor([])
  assert.deepEqual(onlyBacking.notes.map(note => note.pitch), [67])
  assert.deepEqual(silence.notes, [])
  assert.equal(onlyBacking.ticks, 1200)
  assert.equal(silence.ticks, onlyBacking.ticks)
  assert.equal(silence.seconds, onlyBacking.seconds)
})
