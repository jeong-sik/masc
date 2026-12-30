import test from 'node:test'
import assert from 'node:assert/strict'
import { mkdtemp, rm } from 'node:fs/promises'
import { join } from 'node:path'
import { tmpdir } from 'node:os'
import { encodeMidiFile, importMidiSource, midiSourceFromEvents, midiSourcePattern, tempoEvent } from '../midi-source.mjs'
import { studioCommand } from '../studio-command.mjs'
import { barsSelection, selectionBar, selectionSpan, proposalAudition } from '../studio-web/proposal-audition.mjs'

test('selects a performed GP occurrence or MIDI bars, including silence after the last MIDI note', () => {
  const song = { ppq: 480, meters: [{ tick: 2400, numerator: 3, denominator: 8 }] }
  assert.deepEqual(selectionSpan(song, 2900, 1930, 3000),
    { firstBar: 2, lastBar: 3, startTick: 1920, endTick: 3120 })
  assert.equal(selectionSpan({ ppq: 1, meters: [{ tick: 0, numerator: 1, denominator: 8 }] }, 0, 2, 3), null)
  song.bars = [{ tick: 0, end: 240, index: 0 }, { tick: 240, end: 2160, index: 1 }, { tick: 2160, end: 2400, index: 0 }]
  assert.deepEqual(selectionBar(song, 2400, 2400), { startTick: 2160, endTick: 2400, bar: 1 })
})

test('bars counted by number give their ticks under the time signatures, within the song', () => {
  // 4/4 for two bars, then 3/4.
  const song = { ppq: 480, meters: [{ tick: 0, numerator: 4, denominator: 4 }, { tick: 3840, numerator: 3, denominator: 4 }] }
  assert.deepEqual(barsSelection(song, 2, 3, 10000), { startTick: 1920, endTick: 5280, firstBar: 2, lastBar: 3 })
  assert.equal(barsSelection(song, 1, 9, 5000), null)
  for (const [first, last] of [[0, 1], [3, 2], [1.5, 2]]) assert.equal(barsSelection(song, first, last, 10000), null)
})

test('auditions a saved range with the entering guitar, exact tempo changes and a transient bass, without saving', async () => {
  const root = await mkdtemp(join(tmpdir(), 'studio-audition-'))
  const meta = (tick, type, data) => ({ tick, kind: 'meta', type, data })
  const ch = (tick, ...bytes) => ({ tick, kind: 'channel', bytes })
  const stop = new AbortController()
  try {
    const original = Buffer.from(await encodeMidiFile({ division: 480, tracks: [[
      meta(0, 0x51, [0x07, 0xa1, 0x20]), ch(0, 0xc0, 29), ch(30, 0x90, 50, 105), ch(35, 0x80, 50, 1),
      meta(48, 0x51, [0x0f, 0x42, 0x40]), ch(50, 0x90, 57, 89), ch(100, 0x80, 57, 90),
      meta(115, 0x51, [0x07, 0xa1, 0x20]), ch(120, 0x90, 60, 80), ch(155, 0x80, 60, 59),
      meta(160, 0x2f, []),
    ]] }))
    const song = await studioCommand(root, { op: 'import', name: 'Guitar.mid', data: original.toString('base64') })
    const proposal = { project_id: song.id, expected_revision: song.revision, part_id: song.tracks[0].id,
      start_tick: 80, end_tick: 150, new_part: { name: 'Bass', program: 34 }, channel: 1,
      notes: [{ tick: 81, duration: 69, pitch: 40, velocity: 90 }] }
    const heard = []
    let players = 0, stops = 0
    const audition = proposalAudition({
      signal: stop.signal, command: () => assert.fail('listening to a proposal needs no host command'),
      createPlayer(listener) {
        players += 1
        return { stop() { stops += 1 }, close() {}, async play(make, wish, tick) {
          heard.push({ midi: midiSourcePattern(importMidiSource(await make())), wish, tick })
          listener.began()
        } }
      },
    }, error => assert.fail(error))
    assert.equal(await audition.play({ song, proposal, proposed: false, audibleTracks: [] }), true)
    assert.equal(heard[0].midi.ticks, 70)
    assert.deepEqual(heard[0].midi.notes.map(n => [n.pitch, n.start, n.duration]), [[57, 0, 20], [60, 40, 30]])
    assert.deepEqual(heard[0].midi.events.filter(e => tempoEvent(e)).map(e => [e.tick, tempoEvent(e).value]), [[0, 60], [35, 120]])
    assert.equal(await audition.play({ song, proposal, proposed: true }), true)
    assert(heard[1].midi.notes.some(n => n.channel === 1 && n.pitch === 40 && n.start === 1 && n.duration === 69))
    assert(heard[1].midi.events.some(event => event.bytes?.[0] === 0xc1 && event.bytes[1] === 34))
    assert.deepEqual([heard[1].wish.repeat, heard[1].tick], [{ startTick: 0, endTick: 70 }, 0])
    // In the place of its source it has the sound of the source, which is silent.
    assert.equal(await audition.play({ song, proposal, proposed: true, sound: { program: 29 } }), true)
    assert.deepEqual(heard.at(-1).midi.notes.map(n => [n.channel, n.pitch]), [[1, 40]])
    assert(heard.at(-1).midi.events.some(event => event.bytes?.[0] === 0xc1 && event.bytes[1] === 29))
    // A request whose source is a Cubase audio track names no MIDI track;
    // the song and a drum proposal still play.
    const { part_id: _source, ...fromAudio } = proposal
    const drums = { ...fromAudio, track_index: 1, new_part: { name: 'Drums', percussion: true }, channel: 9 }
    assert.equal(await audition.play({ song, proposal: drums, proposed: false, audibleTracks: [song.tracks[0].id] }), true)
    assert.equal(await audition.play({ song, proposal: drums, proposed: true }), true)
    assert(heard.at(-1).midi.notes.some(n => n.channel === 9 && n.pitch === 40))
    const before = stops
    stop.abort()
    assert.deepEqual([players, stops], [1, before + 1])
    assert.equal((await studioCommand(root, { op: 'open', id: song.id })).revision, song.revision)
  } finally {
    stop.abort()
    await rm(root, { recursive: true, force: true })
  }
})

test('hears new drums in the place of the drums of the file, which share their channel', async () => {
  const stop = new AbortController(), heard = []
  const audition = proposalAudition({ signal: stop.signal, createPlayer: listener => ({ stop() {}, close() {}, async play(make) {
    heard.push(midiSourcePattern(importMidiSource(await make())))
    listener.began()
  } }) }, error => assert.fail(error))
  const ch = (tick, ...bytes) => ({ tick, kind: 'channel', bytes })
  const root = await mkdtemp(join(tmpdir(), 'studio-audition-'))
  try {
    const original = Buffer.from(await encodeMidiFile({ division: 480, tracks: [
      [ch(0, 0x90, 60, 80), ch(960, 0x80, 60, 0), { tick: 960, kind: 'meta', type: 0x2f, data: [] }],
      [ch(0, 0x99, 38, 90), ch(240, 0x89, 38, 0), ch(480, 0x99, 38, 90), ch(720, 0x89, 38, 0), { tick: 960, kind: 'meta', type: 0x2f, data: [] }],
    ] }))
    const song = await studioCommand(root, { op: 'import', name: 'Beat.mid', data: original.toString('base64') })
    const drums = song.tracks.find(track => track.channel === 9)
    const proposal = { project_id: song.id, expected_revision: song.revision, part_id: drums.id, replace: true, start_tick: 0, end_tick: 960,
      new_part: { name: 'Beat', percussion: true }, channel: 9, notes: [{ tick: 120, duration: 480, pitch: 38, velocity: 70 }] }
    assert.equal(await audition.play({ song, proposal, proposed: true, sound: { program: 0 } }), true)
    assert.deepEqual(heard[0].notes.map(n => [n.channel, n.pitch, n.start, n.duration]).sort((a, b) => a[0] - b[0]), [[0, 60, 0, 960], [9, 38, 120, 480]])
    assert.equal(await audition.play({ song, proposal, proposed: false }), true)
    assert.deepEqual(heard[1].notes.filter(n => n.channel === 9).map(n => n.start), [0, 480])
  } finally {
    stop.abort()
    await rm(root, { recursive: true, force: true })
  }
})

test('says of each audition whether it began, and why it did not', async () => {
  const stop = new AbortController(), broken = []
  let host
  const audition = proposalAudition({ signal: stop.signal, createPlayer(listener) {
    host = listener
    return { play() {}, stop() {}, close() {} }
  } }, error => broken.push(error.message))
  const midi = midiSourceFromEvents([{ tick: 0, kind: 'meta', type: 0x2f, data: [] }], { ppq: 480 })
  const song = { id: 'song', kind: 'midi', revision: 'r', midi, parts: [], tracks: [] }
  const request = { song, proposal: { project_id: song.id, expected_revision: song.revision, start_tick: 4, end_tick: 8 }, proposed: false }
  const first = audition.play(request), second = audition.play(request)
  assert.equal(await first, false)
  host.began()
  assert.equal(await second, true)
  const third = audition.play(request)
  audition.stop()
  assert.equal(await third, false)
  const fourth = audition.play(request)
  host.failed(new Error('no such instrument'), false)
  await assert.rejects(fourth, /no such instrument/)
  const fifth = audition.play(request)
  host.began()
  assert.equal(await fifth, true)
  host.failed(new Error('the audio thread broke'), false)
  assert.deepEqual(broken, ['the audio thread broke'])
  await assert.rejects(audition.play({ ...request, song: { ...song, revision: 'another' } }))
})

test('a note is heard as long as it is written, through the tempos of its place, in the sound of its track', async () => {
  const { noteMidi } = await import('../studio-web/note-midi.mjs')
  const tempos = [{ tick: 0, bpm: 120 }, { tick: 480, bpm: 100 }, { tick: 960, bpm: 60 }, { tick: 1200, bpm: 80 }]
  const heard = async (note, sound) => midiSourcePattern(importMidiSource(await noteMidi({ ppq: 480, tempos }, note, sound)))
  const note = await heard({ channel: 2, pitch: 52, velocity: 90, tick: 480, duration: 720 }, { program: 33, level: 100, pan: 20 })
  assert.equal(note.timing.ppq, 480)
  assert.deepEqual(note.notes.map(n => [n.channel, n.pitch, n.velocity, n.start, n.duration]), [[2, 52, 90, 0, 720]])
  assert.deepEqual(note.events.filter(e => tempoEvent(e)).map(e => [e.tick, Math.round(tempoEvent(e).value)]), [[0, 100], [480, 60]])
  assert.deepEqual(note.events.filter(e => e.bytes && e.bytes[0] >> 4 !== 9 && e.bytes[0] >> 4 !== 8).map(e => [...e.bytes]),
    [[0xc2, 33], [0xb2, 7, 100], [0xb2, 10, 20]])
})

test('the first key lasts until its own release if the previous release falls after it at entry', async () => {
  const { auditionMidi } = await import('../studio-audition-midi.mjs')
  const ch = (tick, ...bytes) => ({ tick, kind: 'channel', bytes })
  const bytes = await encodeMidiFile({ division: 480, tracks: [[
    ch(0, 0x90, 60, 80), ch(1920, 0x90, 60, 96), ch(1920, 0x80, 60, 7),
    ch(1920, 0x90, 65, 77), ch(1920, 0x80, 65, 9), ch(2160, 0x80, 60, 42),
    ch(2280, 0x90, 67, 80), { tick: 2400, kind: 'meta', type: 0x2f, data: [] },
  ]] })
  const heard = midiSourcePattern(importMidiSource(await auditionMidi(bytes, { startTick: 1920, endTick: 2280 })))
  assert.deepEqual(heard.notes.map(n => [n.pitch, n.velocity, n.start, n.duration]), [[65, 77, 0, 0], [60, 96, 0, 240]])
  assert.deepEqual(heard.diagnostics, [])
  assert.deepEqual(heard.events.filter(e => e.bytes?.[0] === 0x80).map(e => e.bytes[2]), [9, 42])
  const rest = midiSourcePattern(importMidiSource(await auditionMidi(bytes, { startTick: 2400, endTick: 2880 })))
  assert.deepEqual([rest.notes, rest.diagnostics], [[], []])
})

test('a released pedal-held key sounds at entry, yields to a retrigger and releases on pedal-up', async () => {
  const { auditionMidi } = await import('../studio-audition-midi.mjs')
  const ch = (tick, ...bytes) => ({ tick, kind: 'channel', bytes })
  const original = await encodeMidiFile({ division: 480, tracks: [[
    ch(0, 0x90, 50, 80), ch(1, 0xb0, 64, 127), ch(2, 0x80, 50, 79),
    ch(2, 0x91, 52, 100), ch(3, 0x81, 52, 78), // same port, separate channel has no sustain
    ch(7, 0x90, 50, 96), ch(8, 0x90, 50, 0), ch(9, 0xb0, 64, 0),
    ch(10, 0xb0, 64, 127), ch(10, 0x90, 55, 77), ch(11, 0x80, 55, 76),
    { tick: 20, kind: 'meta', type: 0x2f, data: [] },
  ]] })
  const clip = midiSourcePattern(importMidiSource(await auditionMidi(original, { startTick: 5, endTick: 15 })))
  assert.deepEqual(clip.notes.map(note => [note.pitch, note.start, note.duration, note.velocity]), [
    [50, 0, 2, 80], [50, 2, 2, 96], [55, 5, 5, 77],
  ])
  assert.deepEqual(clip.events.filter(e => e.bytes?.[0] === 0x80).map(e => e.bytes[2]), [79, 76])
  // A repeated range opens bars after the end of the song, which are silent.
  const after = midiSourcePattern(importMidiSource(await auditionMidi(original, { startTick: 1920, endTick: 3840 })))
  assert.deepEqual([after.notes, after.ticks], [[], 1920])
})
