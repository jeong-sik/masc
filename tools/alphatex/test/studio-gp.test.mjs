import assert from 'node:assert/strict'
import { mkdtemp, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import * as engine from '@coderline/alphatab'
import { exportMidiSource, midiSourceFromEvents, midiSourcePattern, tempoEvent } from '../midi-source.mjs'
import { playScore } from '../score-midi.mjs'
import { playImportedScore } from '../studio-import.mjs'
import { gpBinaryFixture } from './gp-binary-fixture.mjs'
import { powerTabFixture } from './powertab-fixture.mjs'
import { studioCommand } from '../studio-command.mjs'
import { guitarProBytes } from '../studio-gp.mjs'
import { exportableScore } from '../studio-web/gp-staff-input.mjs'
import { transformed } from '../studio-web/score-draft.mjs'
import { emptySheet, stringsFor, tunings } from '../studio-sheet.mjs'

const { model } = engine

async function workspace(t) {
  const root = await mkdtemp(join(tmpdir(), 'studio-gp-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  return request => studioCommand(root, request)
}

const strike = (id, tick, pitch, duration) => ({ id, tick, pitch, duration, velocity: 88 })
const heard = midi => midiSourcePattern(midi).notes.map(n => [n.track, n.start, n.pitch, n.duration])
  .sort((a, b) => a[0] - b[0] || a[1] - b[1] || a[2] - b[2])
const gp = async (run, song, draft) => {
  const file = await run({ op: 'export', id: song.id, revision: song.revision, format: 'gp', ...draft })
  return playScore(Buffer.from(file.data, 'base64'))
}

test('GP text follows the binary source through reopen, save as and editable MIDI copy', async t => {
  const run = await workspace(t)
  for (const version of [3, 4, 5]) {
    const name = 'sample.GP' + version, bytes = gpBinaryFixture(version)
    const data = Buffer.from(bytes).toString('base64')
    const project = await run({ op: 'import', name, data, gpEncoding: 'euc-kr' })
    assert.equal(project.title, '한글')
    assert.equal(project.tracks[0].name, '한글')
    const saved = await run({ op: 'open', id: project.id })
    assert.deepEqual(saved.source, { name, data, gpEncoding: 'euc-kr' })
    const { score } = await playImportedScore(saved.source.name, bytes, { gpEncoding: saved.source.gpEncoding })
    assert.equal(score.artist, '한글 A')
    const beat = score.tracks[0].staves[0].bars[0].voices[0].beats[0]
    if (version >= 4) assert.equal(beat.lyrics[0], '한글')
    assert.equal(beat.notes[0].realValue, 67)
    const copy = await run({ op: 'save-as', id: saved.id, revision: saved.revision, title: '공연' })
    assert.deepEqual((await run({ op: 'open', id: copy.id })).source, saved.source)
    const midi = await run({ op: 'save-as', id: copy.id, revision: copy.revision, format: 'midi', title: 'MIDI' })
    assert.equal(midi.source.gpEncoding, undefined)
    assert.equal(midi.tracks[0].name, '한글')
    assert.equal(midi.tracks[0].notes[0].pitch, 67)
    assert.equal(midi.sheet.staves[0].positions[0].string, 1)
    assert.deepEqual(await run({ op: 'export', id: saved.id, format: 'original' }), { name, data })
  }
})

test('bad GP input never publishes and an explicit text choice does not change the next default', async t => {
  const run = await workspace(t)
  const bytes = gpBinaryFixture(5, [0x63, 0x61, 0x66, 0xe9])
  const file = { op: 'import', name: 'sample.gp5', data: Buffer.from(bytes).toString('base64') }
  for (const change of [{ gpEncoding: null }, { gpEncoding: 'cp-unknown' }, { name: 'wrong.gp3' },
    { firstBar: 'pickup' }, { name: 'sample.ptb', data: Buffer.from(powerTabFixture()).toString('base64'), gpEncoding: 'euc-kr' },
    { data: Buffer.from(bytes.subarray(0, 42)).toString('base64') }]) {
    await assert.rejects(run({ ...file, ...change }))
  }
  assert.deepEqual((await run({ op: 'list' })).projects, [])
  const utf = gpBinaryFixture(3, new TextEncoder().encode('여름'))
  const made = await run({ op: 'import', name: 'new.gp3', data: Buffer.from(utf).toString('base64'), gpEncoding: 'utf-8' })
  assert.equal(made.title, '여름')
  assert.equal((await run(file)).title, 'café')
})

test('Studio GP carries chord fingering, a capo, triplets, held strings, meter changes and a silent tail', async t => {
  const run = await workspace(t)
  const start = await run({ op: 'new', title: '작업실 1', instrument: 'guitar' })
  const guitar = { ...start.parts[0], notes: [
    strike('low', 0, 40, 720), strike('upper', 0, 66, 720),
    strike('a', 960, 61, 320), strike('b', 1280, 62, 320), strike('c', 1600, 64, 320),
    strike('held', 3360, 60, 960), strike('last', 3840, 64, 240),
  ] }
  const bass = { id: 'bass', name: 'Bass', channel: 1, program: 33,
    notes: [strike('root', 0, 28, 1920), strike('later', 3840, 35, 240)] }
  const sheet = {
    endTick: 9600, sections: [{ startTick: 0, endTick: 3840, label: '첫 구간', tonic: 'F', scale: 'major', chord: 'F' }],
    staves: [{ id: guitar.id, instrument: { tuning: tunings['Drop D'], capo: 2, frets: 24, clef: 'treble8' },
      positions: [{ id: 'upper', string: 2 }] }],
    clock: { tempos: [{ tick: 0, bpm: 100 }, { tick: 3840, bpm: 80 }], moves: [],
      meters: [{ tick: 0, numerator: 4, denominator: 4 }, { tick: 3840, numerator: 3, denominator: 4 }] },
  }
  const saved = await run({ op: 'save', id: start.id, revision: start.revision, parts: [guitar, bass], sheet })
  const { score, bars, midi } = await gp(run, saved)
  assert.equal(score.title, start.title)
  assert.ok(score.masterBars[0].section.text.includes(sheet.sections[0].label))
  assert.deepEqual(score.tracks.map(track => track.name), [guitar.name, bass.name])
  const [lead, low] = score.tracks.map(track => track.staves[0])
  assert.deepEqual(lead.tuning, tunings['Drop D'])
  assert.equal(lead.capo, 2)
  assert.deepEqual(low.tuning, tunings.Bass)
  const beats = lead.bars[0].voices[0].beats
  assert.equal(beats[0].dots, 1)
  assert.ok(beats[0].notes.some(n => n.string === 5 && n.fret === 5))
  assert.ok(beats[0].notes.some(n => n.string === 1 && n.fret === 0))
  assert.equal(beats.find(b => b.playbackStart === 960).tupletNumerator, 3)
  assert.deepEqual(bars.map(b => [b.tick, b.end]), [[0, 3840], [3840, 6720], [6720, 9600]])
  assert.deepEqual(midiSourcePattern(midi).events.map(tempoEvent).filter(Boolean).map(t => [t.tick, t.value]),
    [[0, 100], [3840, 80]])
  assert.deepEqual(heard(midi), [
    [0, 0, 40, 720], [0, 0, 66, 720], [0, 960, 61, 320], [0, 1280, 62, 320],
    [0, 1600, 64, 320], [0, 3360, 60, 960], [0, 3840, 64, 240],
    [1, 0, 28, 1920], [1, 3840, 35, 240],
  ])
  assert.equal((await run({ op: 'revision', id: saved.id })).revision, saved.revision)
  const file = await run({ op: 'export', id: saved.id, format: 'gp' })
  const gpSource = await run({ op: 'import', ...file })
  const fork = await run({ op: 'save-as', id: gpSource.id, revision: gpSource.revision, format: 'midi', title: '편집용' })
  const editable = await run({ op: 'open', id: fork.id })
  assert.equal(editable.kind, 'midi')
  const track = editable.tracks.find(t => t.notes.some(n => n.pitch === 66))
  const upper = track.notes.find(n => n.pitch === 66)
  const staff = editable.sheet.staves.find(s => s.id === track.id)
  assert.equal(staff.instrument.capo, 2)
  assert.deepEqual(staff.instrument.tuning, tunings['Drop D'])
  assert.equal(stringsFor(editable.sheet, track).get(upper.id), 2)
  const edits = [{ kind: 'change', id: upper.id, pitch: 67 }]
  const edited = await run({ op: 'save', id: fork.id, revision: fork.revision, edits })
  assert.equal((await run({ op: 'export', id: gpSource.id, format: 'original' })).data, file.data)
  const reread = await gp(run, edited)
  assert.ok(heard(reread.midi).some(n => n[1] === 0 && n[2] === 67))
})

test('a tied forte does not mask a softer new attack in the next GP beat', async t => {
  const run = await workspace(t)
  const song = await run({ op: 'new', instrument: 'guitar', title: 'Dynamics' })
  const at = (note, from) => transformed([note], 'dynamics', { from })[0][1]
  const track = { ...song.parts[0], notes: [
    at(strike('held', 0, 64, 1920), 'f'), at(strike('soft', 960, 60, 960), 'p'),
  ] }
  const { score } = await gp(run, song, { parts: [track] })
  const beats = score.tracks[0].staves[0].bars[0].voices[0].beats
  assert.deepEqual(beats.filter(b => b.notes.length).map(b => b.dynamics), [model.DynamicValue.F, model.DynamicValue.P])
})

test('export uses the unsaved MIDI track at its source PPQ and does not alter the project', async t => {
  const run = await workspace(t)
  const channel = (tick, ...bytes) => ({ tick, kind: 'channel', bytes })
  const original = midiSourceFromEvents([
    channel(0, 0xc0, 0), channel(0, 0x90, 60, 90), channel(480, 0x80, 60, 0),
    { tick: 1920, kind: 'meta', type: 0x2f, data: [] },
  ], { ppq: 480 })
  const data = Buffer.from(exportMidiSource(original)).toString('base64')
  const song = await run({ op: 'import', name: 'keys.mid', data })
  const id = song.tracks[0].notes[0].id
  const { score, midi } = await gp(run, song, { edits: [{ kind: 'change', id, tick: 120, duration: 240, pitch: 65 }] })
  const [keys] = score.tracks
  assert.equal(keys.playbackInfo.program, 0)
  assert.equal(keys.staves[0].isStringed, false)
  assert.equal(keys.staves[0].showStandardNotation, true)
  assert.equal(keys.staves[0].showTablature, false)
  assert.deepEqual(heard(midi), [[0, 240, 65, 480]])
  assert.deepEqual(heard((await run({ op: 'open', id: song.id })).midi), [[0, 0, 60, 480]])
  assert.equal((await run({ op: 'export', id: song.id, format: 'original' })).data, data)
})

test('percussion notation plays kit keys, including overlapping hits with independent releases', async t => {
  const run = await workspace(t)
  const song = await run({ op: 'new', title: 'Kit' })
  const drums = { id: 'kit', name: 'Kit', program: 0, channel: 9, notes: [
    strike('kick', 0, 36, 480), strike('cymbal', 0, 42, 240),
    strike('snare', 240, 38, 240), strike('pair', 240, 42, 240),
  ] }
  const { score, midi } = await gp(run, song, { parts: [drums] })
  assert.ok(score.tracks[0].staves[0].isPercussion)
  assert.deepEqual(heard(midi), [[0, 0, 36, 480], [0, 0, 42, 240], [0, 240, 38, 240], [0, 240, 42, 240]])
})

test('fractional BPM before an attack and at a later beat survives the GP writer and the MIDI clock', () => {
  const later = 60_000_000 / 460001
  const song = { title: 'Clock', kind: 'midi', ppq: 960, ticks: 3840,
    tempos: [{ tick: 0, bpm: 93.75 }, { tick: 960, bpm: later }],
    meters: [{ tick: 0, numerator: 4, denominator: 4 }],
    tracks: [{ id: 'keys', name: 'Keys', channel: 0, program: 0, notes: [strike('after', 960, 60, 960)] }], parts: [] }
  const original = structuredClone(song)
  const { score, midi } = playScore(guitarProBytes(song))
  assert.deepEqual(score.masterBars[0].tempoAutomations.map(event => [event.ratioPosition, event.value]),
    [[0, 93.75], [0.25, later]])
  const played = midiSourcePattern(midi)
  assert.deepEqual(played.events.map(tempoEvent).filter(Boolean).map(t => [t.tick, t.micros]),
    [[0, 640000], [960, 460001]])
  assert.equal(played.notes[0].seconds, 0.64)
  assert.deepEqual(heard(midi), [[0, 960, 60, 960]])
  assert.deepEqual(song, original)
})

test('a playable chain of overlapping bass strings exports without changing its timing or fixed positions', () => {
  const notes = [strike('one', 0, 45, 960), strike('two', 480, 46, 960), strike('three', 960, 40, 960)]
  const song = { title: 'Overlap', kind: 'midi', ppq: 960, ticks: 3840,
    tempos: [{ tick: 0, bpm: 120 }], meters: [{ tick: 0, numerator: 4, denominator: 4 }],
    tracks: [{ id: 'lead', name: 'Lead', channel: 0, program: 27, notes }], parts: [] }
  const { score, midi } = playScore(guitarProBytes(song))
  const beats = score.tracks[0].staves[0].bars[0].voices[0].beats
  const attacks = beats.flatMap(beat => beat.notes.filter(n => !n.isTieDestination).map(n => [n.string, n.fret]))
  assert.deepEqual(attacks, [[1, 5], [2, 1], [1, 0]])
  assert.deepEqual(heard(midi), notes.map(n => [0, n.tick, n.pitch, n.duration]))
  const instrument = { tuning: tunings.Guitar, capo: 0, frets: 24, clef: 'treble8' }
  const staff = { id: 'lead', instrument, positions: [{ id: 'one', string: 5 }] }
  assert.throws(() => guitarProBytes({ ...song, sheet: { ...emptySheet, staves: [staff] } }),
    error => error.cause?.kind === 'fingering' && error.cause.pitch === 40)
})

test('a new part without strikes still opens as a full bar with a playable clock', async t => {
  const run = await workspace(t)
  const song = await run({ op: 'new', title: '빈 마디', instrument: 'guitar' })
  const { bars, midi } = await gp(run, song)
  assert.deepEqual(bars.map(bar => [bar.tick, bar.end]), [[0, 3840]])
  assert.deepEqual(heard(midi), [])
})

test('an empty guitar retains its instrument and tuning when sounding staves fill the first MIDI port', async t => {
  const run = await workspace(t)
  const tracks = Array.from({ length: 15 }, (_, i) => ({
    id: 'keys-' + i, name: 'Keys ' + i, channel: i < 9 ? i : i + 1, program: 0,
    notes: [strike('strike-' + i, 0, 48 + i, 960)],
  }))
  const silent = { id: 'guitar', name: 'Empty guitar', channel: 0, program: 27, notes: [] }
  const instrument = { tuning: tunings['Drop D'], capo: 2, frets: 24, clef: 'treble8' }
  const bytes = guitarProBytes({ title: 'Full port', kind: 'midi', ppq: 960, ticks: 3840,
    tempos: [{ tick: 0, bpm: 120 }], meters: [{ tick: 0, numerator: 4, denominator: 4 }],
    tracks: [...tracks, silent], parts: [], sheet: { ...emptySheet, staves: [{ id: silent.id, instrument, positions: [] }] } })
  const song = await run({ op: 'import', name: 'full.gp', data: Buffer.from(bytes).toString('base64') })
  const copy = await run({ op: 'save-as', id: song.id, revision: song.revision, format: 'midi', title: 'Copy' })
  const editable = await run({ op: 'open', id: copy.id })
  assert.deepEqual(editable.tracks.map(t => t.name), [...tracks, silent].map(t => t.name))
  const guitar = editable.tracks.at(-1)
  assert.equal(guitar.program, silent.program)
  assert.deepEqual(guitar.notes, [])
  assert.deepEqual(editable.sheet.staves.find(s => s.id === guitar.id).instrument, instrument)
  const { score, midi } = await gp(run, editable)
  assert.equal(score.tracks.length, 16)
  assert.equal(score.tracks.at(-1).staves[0].capo, 2)
  assert.deepEqual(heard(midi), tracks.map((track, i) => [i, 0, track.notes[0].pitch, 960]))
})

test('a silent pickup lasting a whole note before a new meter keeps the next attack in place', async t => {
  const run = await workspace(t)
  const song = await run({ op: 'new', title: 'Pickup', instrument: 'guitar' })
  const sheet = { ...emptySheet, endTick: 6720, clock: { moves: [], tempos: [{ tick: 0, bpm: 120 }],
    meters: [{ tick: 0, numerator: 5, denominator: 4 }, { tick: 3840, numerator: 3, denominator: 4 }] } }
  const part = { ...song.parts[0], notes: [strike('after', 3840, 60, 960)] }
  const { bars, midi } = await gp(run, song, { sheet, parts: [part] })
  assert.deepEqual(bars.map(bar => [bar.tick, bar.end]), [[0, 3840], [3840, 6720]])
  assert.deepEqual(heard(midi), [[0, 3840, 60, 960]])
})

test('an unwriteable duration, a pitch outside the neck and a broken inner bar leave no new revision', async t => {
  const run = await workspace(t)
  const song = await run({ op: 'new', title: '실패 확인', instrument: 'guitar' })
  const part = song.parts[0]
  await assert.rejects(gp(run, song, { parts: [{ ...part, notes: [strike('duration', 0, 60, 97)] }] }),
    { cause: { kind: 'duration', ticks: 97, ppq: 960 } })
  await assert.rejects(gp(run, song, { parts: [{ ...part, notes: [strike('outside', 0, 99, 480)] }] }),
    { cause: { kind: 'fingering', track: part.id, pitch: 99 } })
  const sheet = { ...emptySheet, endTick: 7680, clock: { moves: [], tempos: [{ tick: 0, bpm: 120 }],
    meters: [{ tick: 0, numerator: 4, denominator: 4 }, { tick: 4800, numerator: 3, denominator: 4 }] } }
  await assert.rejects(gp(run, song, { sheet }), { cause: { kind: 'meter', bar: 2, tick: 4800 } })
  assert.equal((await run({ op: 'revision', id: song.id })).revision, song.revision)
})

test('a DAWproject projection can contain independent pitched voices tied across shorter attacks', () => {
  const song = {
    title: 'Sustain', kind: 'dawproject', ppq: 960, ticks: 3840, tempos: [{ tick: 0, bpm: 120 }],
    meters: [{ tick: 0, numerator: 4, denominator: 4 }], parts: [],
    tracks: [{ id: 'keys', name: 'Keys', channel: 1, program: 0, notes: [
      strike('a', 0, 48, 1920), strike('b', 480, 72, 240), strike('c', 960, 74, 240),
    ] }],
  }
  const bytes = guitarProBytes(song)
  const raw = engine.importer.ScoreLoader.loadScoreFromBytes(bytes, new engine.Settings())
  assert.equal(raw.tracks[0].staves[0].isStringed, true)
  const { score, midi } = playScore(bytes)
  assert.equal(score.tracks[0].staves[0].isStringed, false)
  assert.deepEqual(heard(midi), [[0, 0, 48, 1920], [0, 480, 72, 240], [0, 960, 74, 240]])
  assert.throws(() => guitarProBytes({ ...song, kind: 'gp' }))
  const bar = score.tracks[0].staves[0].bars[0]
  while (bar.voices.length < 5) bar.addVoice(new model.Voice())
  const extra = new model.Beat()
  extra.isEmpty = false
  bar.voices[4].addBeat(extra)
  assert.throws(() => exportableScore(engine, score), /네 성부/)
})
