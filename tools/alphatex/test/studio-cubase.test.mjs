import test from 'node:test'
import assert from 'node:assert/strict'
import { mkdtemp, readdir, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { importMidiSource } from '../midi-source.mjs'
import { cubaseArrangement, cubaseProjectArrangement, importCubase } from '../studio-cubase.mjs'
import { studioCommand } from '../studio-command.mjs'
import { cubaseProject, uint } from './cubase-fixture.mjs'

const second = 48000

async function library(t) {
  const root = await mkdtemp(join(tmpdir(), 'studio-cubase-'))
  t.after(() => rm(root, { recursive: true, force: true }))
  return root
}

// The events of a backing MIDI track, as [tick, status, data1, data2] or
// [tick, 'meta', type, data].
function backingTracks(data) {
  const bytes = Buffer.from(data), tracks = []
  let at = 14
  while (at < bytes.length) {
    const length = bytes.readUInt32BE(at + 4), end = at + 8 + length, events = []
    let pos = at + 8, tick = 0, status = 0
    const vlq = () => { let v = 0, b; do { b = bytes[pos++]; v = v * 128 + (b & 127) } while (b & 128); return v }
    while (pos < end) {
      tick += vlq()
      if (bytes[pos] & 128) status = bytes[pos++]
      if (status === 0xff) { const type = bytes[pos++], n = vlq(); events.push([tick, 'meta', type, [...bytes.subarray(pos, pos + n)]]); pos += n }
      else { events.push([tick, status, bytes[pos], bytes[pos + 1]]); pos += 2 }
    }
    tracks.push(events)
    at = end
  }
  return tracks
}
const name = events => Buffer.from(events.find(e => e[1] === 'meta' && e[2] === 3)?.[3] ?? []).toString()
const noteOns = events => events.filter(e => typeof e[1] === 'number' && (e[1] & 0xf0) === 0x90)

test('a Cubase project becomes backing MIDI of the notes it plays, layered where one pitch overlaps', async () => {
  const bytes = cubaseProject(4, {}, w => {
    w.a.put(uint(3))
    w.track('MInstrumentTrackEvent', 'Keys', [
      () => w.a.object('MMidiPartEvent', () => {
        w.place(1920, 1920, 480)
        w.midiPart('Riff', [
          () => w.note(0, 50, 100, 240), // before the part's window
          () => w.note(480, 60, 100, 480),
          () => w.note(720, 60, 90, 480), // overlaps the note before it
          () => w.note(960.4, 64, 0, 100.2), // between ticks, velocity 0
        ])
      }),
      () => w.a.object('MMidiPartEvent', () => { w.place(7680, 1920, 0, 2); w.midiPart('Muted', [() => w.note(0, 72, 100, 480)]) }),
    ])
    w.track('MDrumTrackEvent', 'Kit', [() => w.a.object('MMidiPartEvent', () => { w.place(0, 1920); w.midiPart('Beat', [() => w.note(0, 36, 110, 120)]) })])
    w.track('MAudioTrackEvent', 'Vox', [() => w.audio(0, second, 0, () => w.clip('Take', 'take.wav'))])
  })
  const { kind, title, warnings, bytes: backing } = await importCubase('song.cpr', bytes)
  assert.deepEqual([kind, title], ['cubase', 'song'])
  assert.deepEqual(warnings.toSorted(), ['Notes of velocity 0 play at velocity 1.', 'Overlapping notes of one pitch are kept on further layers of their track.'])
  importMidiSource(backing)
  const [conductor, keys, layer, kit] = backingTracks(backing)
  assert.deepEqual(conductor.filter(e => e[2] === 0x51).map(e => e[0]), [0])
  assert.deepEqual([name(keys), name(layer), name(kit)], ['Keys', 'Keys (2)', 'Kit'])
  // Part start minus offset plus the note's own start; only the window plays.
  // Source tracks take channels from the top down; drums take channel 10 on
  // MIDI port 1, apart from the port 0 that added parts play on.
  assert.deepEqual(noteOns(keys).map(e => [e[0], e[1], e[2], e[3]]), [[1920, 0x9f, 60, 100], [2400, 0x9f, 64, 1]])
  assert.deepEqual(noteOns(layer).map(e => [e[0], e[1], e[2]]), [[2160, 0x9e, 60]])
  assert.deepEqual(noteOns(kit).map(e => [e[0], e[1], e[2]]), [[0, 0x99, 36]])
  assert.deepEqual([keys, kit].map(events => events.find(e => e[1] === 'meta' && e[2] === 0x21)?.[3] ?? null), [null, [1]])
  // 2400.4 + 100.2 ends at 2500.6, the nearest whole tick 2501.
  assert.equal(keys.find(e => e[1] === 0x8f && e[2] === 64)[0], 2501)
})

test('a tempo ramp plays as sixteenth steps that last as long as the ramp', async () => {
  // 120 BPM at tick 0, ramping evenly in beats to 60 BPM at tick 1920: the
  // four beats take 4 ln 2 seconds. A note plays past the ramp, so the tempo
  // map reaches its end.
  const seconds = 4 * Math.log(2)
  const bytes = cubaseProject(4, { tempo: [[120, 0, 0, 0], [60, 1920, seconds, 1]] }, w => {
    w.a.put(uint(1))
    w.track('MInstrumentTrackEvent', 'Keys', [() => w.a.object('MMidiPartEvent', () => { w.place(0, 3840); w.midiPart('Riff', [() => w.note(1920, 60, 100, 480)]) })])
  })
  const { warnings, bytes: backing } = await importCubase('ramp.cpr', bytes)
  assert.deepEqual(warnings, ['Tempo ramps play as a step every sixteenth note.'])
  const tempos = backingTracks(backing)[0].filter(e => e[2] === 0x51).map(([tick, , , d]) => [tick, (d[0] << 16) | (d[1] << 8) | d[2]])
  assert.deepEqual(tempos.map(t => t[0]), [...Array.from({ length: 16 }, (_, i) => i * 120), 1920])
  const total = tempos.slice(0, 16).reduce((sum, [, micros]) => sum + micros * 120 / 480 / 1e6, 0)
  assert.ok(Math.abs(total - seconds) < 1e-4, String(total))
  assert.equal(tempos.at(-1)[1], 1e6)
})

test('the arrangement summary keeps what MIDI cannot hold, read from the stored CPR on each request', async t => {
  const bytes = cubaseProject(4, {}, w => {
    w.a.put(uint(2))
    w.track('MAudioTrackEvent', 'Vox', [
      () => w.audio(1920, 2 * second, second / 2, () => w.clip('Take', 'take.wav'),
        { name: 'Lead', volume: 0.5, color: 2, muted: true, fadeIn: [[0, 0], [second / 4, 1]] }),
    ], 'MListNode', { color: 8 })
    w.track('MMarkerTrackEvent', 'Markers', [() => w.marker('MMarkerEvent', 'Chorus', 1, 3840, 0)])
  })
  const arrangement = cubaseProjectArrangement(bytes)
  assert.deepEqual(arrangement.tracks[0], {
    index: 0, name: 'Vox', kind: 'Audio', depth: 0, color: '#30cccc',
    events: [{ index: 0, type: 'audio', start_tick: 1920, muted: true, layer: -1, end_tick: 3840, name: 'Lead', clip: 'Take', file: 'take.wav',
      offset_s: 0.5, volume_db: -6.02, fade_in_s: 0.25, fade_out_s: 0, color: '#e5ba3b' }],
  })
  assert.equal(arrangement.tracks[1].color, '#929395')
  assert.deepEqual(arrangement.markers, [{ start_tick: 3840, name: 'Chorus' }])
  assert.deepEqual(arrangement.complete, { track_list: true, timeline: true })
  // An event crossfaded from an earlier one names it.
  const crossfaded = cubaseProject(4, {}, w => {
    w.a.put(uint(1))
    let first
    w.track('MAudioTrackEvent', 'Vox', [
      () => { first = w.audio(0, second, 0, () => w.clip('A', 'a.wav')) },
      () => w.audio(480, second, 0, () => w.clip('B', 'b.wav'), { previous: () => first }),
    ])
  })
  assert.deepEqual(cubaseProjectArrangement(crossfaded).tracks[0].events.map(e => e.crossfade_from), [undefined, 0])
  // It counts as the summary lists events, without markers.
  const marked = cubaseProject(4, {}, w => {
    w.a.put(uint(1))
    let first
    w.track('MAudioTrackEvent', 'Vox', [
      () => w.marker('MMarkerEvent', 'Intro', 1, 0, 0),
      () => { first = w.audio(0, second, 0, () => w.clip('A', 'a.wav')) },
      () => w.audio(480, second, 0, () => w.clip('B', 'b.wav'), { previous: () => first }),
    ])
  })
  assert.deepEqual(cubaseProjectArrangement(marked).tracks[0].events.map(e => [e.index, e.crossfade_from]), [[0, undefined], [1, 0]])
  // A crossfadeFrom pointing to a filtered marker or out-of-list slot is omitted, never -1.
  const unlisted = cubaseArrangement({
    tempo: { points: [{ tick: 0, seconds: 0, bpm: 120 }] },
    tracks: [{
      name: 'Vox', kind: 'Audio', depth: 0,
      events: [
        { type: 'marker', start: 0, name: 'Intro' },
        { type: 'audio', start: 480, length: second, offset: 0, muted: false, layer: 0,
          clip: { name: 'B', file: 'b.wav', secondsPerSample: 1 / 48000 }, crossfadeFrom: 0 },
        { type: 'audio', start: 960, length: second, offset: 0, muted: false, layer: 0,
          clip: { name: 'C', file: 'c.wav', secondsPerSample: 1 / 48000 }, crossfadeFrom: 99 },
      ],
    }],
    trackListComplete: true, timelineComplete: true,
  })
  assert.deepEqual(unlisted.tracks[0].events.map(e => 'crossfade_from' in e), [false, false])
  // The library serves it from the CPR, not from a file kept beside it, so a
  // project imported before a reader change reads as a new import does.
  const root = await library(t)
  const made = await studioCommand(root, { op: 'import', name: 'song.cpr', data: bytes.toString('base64') })
  const [source] = (await readdir(join(root, 'studio-' + made.id, 'sources'))).filter(n => !n.startsWith('.'))
  await writeFile(join(root, 'studio-' + made.id, 'sources', source, 'arrangement.json'), '{"tracks":[]}')
  assert.deepEqual(await studioCommand(root, { op: 'arrangement', id: made.id }), arrangement)
})

test('a Cubase project in the library keeps parts across saves and imports, and each revision its own CPR', async t => {
  const root = await library(t)
  const song = pitch => cubaseProject(4, {}, w => {
    w.a.put(uint(1))
    w.track('MInstrumentTrackEvent', 'Keys', [() => w.a.object('MMidiPartEvent', () => { w.place(0, 1920); w.midiPart('Riff', [() => w.note(0, pitch, 100, 480)]) })])
  })
  const first = song(60), second_ = song(67)
  const made = await studioCommand(root, { op: 'import', name: 'song.cpr', data: first.toString('base64') })
  assert.deepEqual([made.kind, made.tracks.map(t => [t.name, t.notes[0].pitch])], ['cubase', [['Keys', 60]]])
  assert.deepEqual((await studioCommand(root, { op: 'list' })).projects.map(p => p.kind), ['cubase'])
  const part = { id: '00000000-0000-4000-8000-000000000001', name: 'Bass', channel: 3, notes: [{ tick: 0, duration: 480, pitch: 40, velocity: 90 }] }
  const saved = await studioCommand(root, { op: 'save', id: made.id, revision: made.revision, parts: [part] })
  const again = await studioCommand(root, { op: 'reimport', id: made.id, revision: saved.revision, name: 'song.cpr', data: second_.toString('base64') })
  assert.deepEqual([again.tracks[0].notes[0].pitch, again.parts.map(p => p.name)], [67, ['Bass']])
  assert.notEqual(again.revision, saved.revision)
  await assert.rejects(studioCommand(root, { op: 'reimport', id: made.id, revision: saved.revision, name: 'song.cpr', data: second_.toString('base64') }),
    { studioCode: 'conflict' })
  const original = await studioCommand(root, { op: 'export', id: made.id, format: 'original' })
  assert.ok(Buffer.from(original.data, 'base64').equals(second_))
  // An earlier revision still opens with the CPR it was saved against.
  const earlier = await studioCommand(root, { op: 'save-as', id: made.id, revision: saved.revision, title: 'Before' })
  assert.deepEqual([earlier.kind, earlier.tracks[0].notes[0].pitch, earlier.parts.length], ['cubase', 60, 1])
  const folder = join(root, 'studio-' + made.id, 'sources')
  assert.equal((await readdir(folder)).filter(n => !n.startsWith('.')).length, 2)
})

test('refuses a file that is not a Cubase project, and a Cubase import into another kind or with other fields', async t => {
  const root = await library(t)
  await assert.rejects(studioCommand(root, { op: 'import', name: 'song.cpr', data: Buffer.from('not a project').toString('base64') }),
    { studioCode: 'invalid' })
  const cpr = cubaseProject(4, {}, w => { w.a.put(uint(1)); w.track('MAudioTrackEvent', 'Vox', [() => w.audio(0, second, 0, () => w.clip('A', 'a.wav'))]) })
  const data = cpr.toString('base64')
  const phrase = await studioCommand(root, { op: 'new', title: 'Sketch' })
  await assert.rejects(studioCommand(root, { op: 'reimport', id: phrase.id, revision: phrase.revision, name: 'song.cpr', data }),
    { studioCode: 'invalid', message: /only into a Cubase project/ })
  await assert.rejects(studioCommand(root, { op: 'reimport', id: 'native-song', revision: 'x', name: 'song.cpr', data }),
    { studioCode: 'invalid', message: /only into a Cubase project/ })
  await assert.rejects(studioCommand(root, { op: 'arrangement', id: 'native-song' }), { studioCode: 'invalid', message: /kept for Cubase projects/ })
  await assert.rejects(studioCommand(root, { op: 'arrangement', id: phrase.id }), { studioCode: 'invalid', message: /kept for Cubase projects/ })
  const made = await studioCommand(root, { op: 'import', name: 'song.cpr', data })
  await assert.rejects(studioCommand(root, { op: 'reimport', id: made.id, revision: made.revision, name: 'song.cpr', data, title: 'x' }),
    { studioCode: 'invalid', message: /Unexpected import fields/ })
})

const oneTrack = notes => cubaseProject(4, {}, w => {
  w.a.put(uint(1))
  w.track('MInstrumentTrackEvent', 'Keys', [() => w.a.object('MMidiPartEvent', () => { w.place(0, 7680); w.midiPart('Riff', notes(w)) })])
})

test('a part added in Studio survives a CPR that gained a track in Cubase', async t => {
  const root = await library(t)
  const made = await studioCommand(root, { op: 'import', name: 'song.cpr', data: oneTrack(w => [() => w.note(0, 60, 100, 480)]).toString('base64') })
  // A part with its own instrument on the channel a second source track
  // would take next.
  const part = { id: '00000000-0000-4000-8000-000000000002', name: 'Bass', channel: 14, program: 33, notes: [{ tick: 0, duration: 480, pitch: 60, velocity: 90 }] }
  const saved = await studioCommand(root, { op: 'save', id: made.id, revision: made.revision, parts: [part] })
  const grown = cubaseProject(4, {}, w => {
    w.a.put(uint(2))
    w.track('MInstrumentTrackEvent', 'Keys', [() => w.a.object('MMidiPartEvent', () => { w.place(0, 7680); w.midiPart('Riff', [() => w.note(0, 60, 100, 480)]) })])
    w.track('MInstrumentTrackEvent', 'Pad', [() => w.a.object('MMidiPartEvent', () => { w.place(0, 7680); w.midiPart('Pad', [() => w.note(0, 60, 100, 480)]) })])
  })
  const again = await studioCommand(root, { op: 'reimport', id: made.id, revision: saved.revision, name: 'song.cpr', data: grown.toString('base64') })
  assert.deepEqual([again.parts.map(p => [p.name, p.channel]), again.tracks.map(t => [t.name, t.channels])], [[['Bass', 14]], [['Keys', [15]], ['Pad', [13]]]])
})

test('the sound of a Cubase track stays with the track of its name when the CPR is put in again', async t => {
  const root = await library(t)
  const song = (...tracks) => cubaseProject(4, {}, w => {
    w.a.put(uint(tracks.length))
    for (const [name, firstNote = 0] of tracks) w.track('MInstrumentTrackEvent', name, [() => w.a.object('MMidiPartEvent', () => {
      w.place(0, 7680); w.midiPart(name, [() => w.note(firstNote, 60, 100, 480)]) })])
  }).toString('base64')
  const made = await studioCommand(root, { op: 'import', name: 'song.cpr', data: song(['Keys'], ['Vox'], ['Vox']) })
  const sounds = Object.fromEntries([4, 53, 54].map((program, index) => [made.tracks[index].id, { program }]))
  const saved = await studioCommand(root, { op: 'save', id: made.id, revision: made.revision, sounds })
  await studioCommand(root, { op: 'reimport', id: made.id, revision: saved.revision, name: 'song.cpr', data: song(['Vox', 960], ['Pad'], ['Vox', 480], ['Vox']) })
  const again = await studioCommand(root, { op: 'open', id: made.id })
  assert.deepEqual(again.tracks.toSorted((a, b) => a.index - b.index).map(track => [track.name, track.sound?.program]),
    [['Vox', 53], ['Pad', undefined], ['Vox', 54], ['Vox', undefined]])
})

const held = [w => w.note(0, 60, 100, 480), w => w.note(240, 60, 100, 480)]

test('notes that come to overlap in Cubase keep the sound of their track', async t => {
  const root = await library(t), sound = { program: 4, level: 70 }
  const song = notes => oneTrack(w => notes.map(note => () => note(w))).toString('base64')
  const made = await studioCommand(root, { op: 'import', name: 'song.cpr', data: song(held.slice(0, 1)) })
  let state = await studioCommand(root, { op: 'save', id: made.id, revision: made.revision, sounds: { [made.tracks[0].id]: sound } })
  const reimport = async notes => {
    state = await studioCommand(root, { op: 'reimport', id: made.id, revision: state.revision, name: 'song.cpr', data: song(notes) })
    return state.tracks.map(track => [track.name, track.sound])
  }
  assert.deepEqual(await reimport(held), [['Keys', sound], ['Keys (2)', sound]])
  // A layer that is already there keeps what was chosen for it, also nothing.
  state = await studioCommand(root, { op: 'save', id: made.id, revision: state.revision, sounds: { [state.tracks[0].id]: sound } })
  assert.deepEqual(await reimport(held), [['Keys', sound], ['Keys (2)', undefined]])
})

test('a track that is called like a layer keeps its sound when such a layer comes and goes', async t => {
  const root = await library(t)
  const song = keys => cubaseProject(4, {}, w => {
    w.a.put(uint(2))
    for (const [name, notes] of [['Keys', keys], ['Keys (2)', held.slice(0, 1)]]) w.track('MInstrumentTrackEvent', name, [() =>
      w.a.object('MMidiPartEvent', () => { w.place(0, 7680); w.midiPart(name, notes.map(note => () => note(w))) })])
  }).toString('base64')
  const made = await studioCommand(root, { op: 'import', name: 'song.cpr', data: song(held.slice(0, 1)) })
  const sounds = Object.fromEntries(made.tracks.map(track => [track.id, { program: track.name === 'Keys' ? 4 : 56 }]))
  let state = await studioCommand(root, { op: 'save', id: made.id, revision: made.revision, sounds })
  const programs = async keys => {
    state = await studioCommand(root, { op: 'reimport', id: made.id, revision: state.revision, name: 'song.cpr', data: song(keys) })
    return Object.fromEntries(state.tracks.map(track => [track.name, track.sound?.program]))
  }
  assert.deepEqual(await programs(held), { Keys: 4, 'Keys (2)': 56, 'Keys (3)': 4 })
  assert.deepEqual(await programs(held.slice(0, 1)), { Keys: 4, 'Keys (2)': 56 })
})

test('a reimported revision shows the name and warnings of its own CPR', async t => {
  const root = await library(t)
  const overlapping = oneTrack(w => [() => w.note(0, 60, 100, 480), () => w.note(240, 60, 100, 480)])
  const made = await studioCommand(root, { op: 'import', name: 'song.cpr', data: overlapping.toString('base64') })
  assert.equal(made.source.name, 'song.cpr')
  assert.match(JSON.stringify(made), /further layers/)
  const clean = oneTrack(w => [() => w.note(0, 60, 100, 480)])
  const again = await studioCommand(root, { op: 'reimport', id: made.id, revision: made.revision, name: 'song-02.cpr', data: clean.toString('base64') })
  assert.equal(again.source.name, 'song-02.cpr')
  assert.doesNotMatch(JSON.stringify(again), /further layers/)
  assert.equal((await studioCommand(root, { op: 'export', id: made.id, format: 'original' })).name, 'song-02.cpr')
  assert.deepEqual((await studioCommand(root, { op: 'list' })).projects.map(p => p.sourceName), ['song.cpr'])
})

test('an incomplete CPR source is written again, a crafted source name is refused, and no staging folder stays', async t => {
  const { readdir: list, mkdir: makeDir, writeFile: write, readFile: read } = await import('node:fs/promises')
  const { createHash } = await import('node:crypto')
  const root = await library(t)
  const made = await studioCommand(root, { op: 'import', name: 'song.cpr', data: oneTrack(w => [() => w.note(0, 60, 100, 480)]).toString('base64') })
  const folder = join(root, 'studio-' + made.id), sources = join(folder, 'sources')
  // A folder for the next CPR is there but empty, as after a crash.
  const next = oneTrack(w => [() => w.note(0, 67, 100, 480)])
  await makeDir(join(sources, createHash('sha256').update(next).digest('hex')))
  const again = await studioCommand(root, { op: 'reimport', id: made.id, revision: made.revision, name: 'song.cpr', data: next.toString('base64') })
  assert.equal((await studioCommand(root, { op: 'open', id: made.id })).tracks[0].notes[0].pitch, 67)
  assert.equal(again.tracks[0].notes[0].pitch, 67)
  // A folder named for a third CPR holds another CPR's files: it is replaced.
  const { cp } = await import('node:fs/promises')
  const third = oneTrack(w => [() => w.note(0, 72, 100, 480)])
  const firstKey = createHash('sha256').update(oneTrack(w => [() => w.note(0, 60, 100, 480)])).digest('hex')
  await cp(join(sources, firstKey), join(sources, createHash('sha256').update(third).digest('hex')), { recursive: true })
  const latest = await studioCommand(root, { op: 'reimport', id: made.id, revision: again.revision, name: 'song.cpr', data: third.toString('base64') })
  assert.equal(latest.tracks[0].notes[0].pitch, 72)
  const document = JSON.parse(await read(join(folder, 'document.json')))
  await write(join(folder, 'document.json'), JSON.stringify({ ...document, source: '../../outside' }))
  await assert.rejects(studioCommand(root, { op: 'open', id: made.id }), { studioCode: 'invalid', message: /Invalid Cubase source/ })
  assert.deepEqual([...(await list(root)).filter(n => n.startsWith('.studio-import')), ...(await list(sources)).filter(n => n.startsWith('.'))], [])
})

test('of two imports racing for one revision, one wins and the other leaves no CPR behind', async t => {
  const root = await library(t)
  const made = await studioCommand(root, { op: 'import', name: 'song.cpr', data: oneTrack(w => [() => w.note(0, 60, 100, 480)]).toString('base64') })
  const attempts = await Promise.allSettled([62, 64, 65].map(pitch =>
    studioCommand(root, { op: 'reimport', id: made.id, revision: made.revision, name: 'song.cpr', data: oneTrack(w => [() => w.note(0, pitch, 100, 480)]).toString('base64') })))
  assert.equal(attempts.filter(a => a.status === 'fulfilled').length, 1)
  assert.ok(attempts.every(a => a.status === 'fulfilled' || a.reason.studioCode === 'conflict'))
  const sources = (await readdir(join(root, 'studio-' + made.id, 'sources'))).filter(n => !n.startsWith('.'))
  assert.equal(sources.length, 2)
})

test('the TUI imports a Cubase project into the library, and again as a new revision', async t => {
  const { writeFile } = await import('node:fs/promises')
  const { studioRequest } = await import('../music-workbench.mjs')
  const root = await library(t)
  const path = join(root, '..', 'tui-song-' + process.pid + '.cpr')
  t.after(() => rm(path, { force: true }))
  await writeFile(path, cubaseProject(4, {}, w => { w.a.put(uint(1)); w.track('MAudioTrackEvent', 'Vox', []) }))
  const entry = { kind: 'studio-import', path, name: 'tui-song.cpr', library: true }
  const first = await studioRequest(entry, { projectRoot: root })
  assert.deepEqual([first.op, first.folder], ['import', dirname(path)])
  const made = await studioCommand(root, first)
  const second = await studioRequest(entry, { projectRoot: root })
  assert.deepEqual([second.op, second.id, second.revision, second.folder], ['reimport', made.id, made.revision, dirname(path)])
  const again = await studioCommand(root, second)
  assert.deepEqual([again.id, (await studioCommand(root, { op: 'list' })).projects.length], [made.id, 1])
  // A project whose title no longer matches is still found by its file name.
  const { readFile: read } = await import('node:fs/promises')
  const infoPath = join(root, 'studio-' + made.id, 'info.json')
  await writeFile(infoPath, JSON.stringify({ ...JSON.parse(await read(infoPath)), title: 'Renamed' }))
  const third = await studioRequest(entry, { projectRoot: root })
  assert.deepEqual([third.op, third.id], ['reimport', made.id])
})

const instrument = (w, name, notes) => w.track('MInstrumentTrackEvent', name, [() => w.a.object('MMidiPartEvent', () => { w.place(0, 7680); w.midiPart(name, notes) })])

test('source tracks keep clear of the channels added parts use', async () => {
  const one = cubaseProject(4, {}, w => { w.a.put(uint(1)); instrument(w, 'Keys', [() => w.note(0, 60, 100, 480)]) })
  const two = cubaseProject(4, {}, w => { w.a.put(uint(2)); instrument(w, 'Keys', [() => w.note(0, 60, 100, 480)]); instrument(w, 'Pad', [() => w.note(0, 48, 100, 480)]) })
  const channels = async (bytes, reserved) => backingTracks((await importCubase('song.cpr', bytes, { reserved })).bytes).slice(1)
    .map(events => noteOns(events)[0][1] & 15)
  assert.deepEqual(await channels(one), [15])
  assert.deepEqual(await channels(two, [15, 14]), [13, 12])
})

test('more layers than one port holds go to further MIDI ports, and past four ports are refused', async () => {
  // Twenty notes of one pitch stacked at one tick need twenty layers.
  const stacked = count => cubaseProject(4, {}, w => { w.a.put(uint(1)); instrument(w, 'Pad', Array.from({ length: count }, () => () => w.note(0, 60, 100, 480))) })
  const tracks = backingTracks((await importCubase('song.cpr', stacked(20))).bytes).slice(1)
  assert.equal(tracks.length, 20)
  const port = events => events.find(e => e[1] === 'meta' && e[2] === 0x21)?.[3][0] ?? 0
  // A port holds fifteen channels besides the drum channel.
  assert.deepEqual([port(tracks[0]), port(tracks[14]), port(tracks[15]), port(tracks[19])], [0, 0, 1, 1])
  await assert.rejects(importCubase('song.cpr', stacked(61)), /more MIDI channels than four ports hold/)
})

test('drum notes of one pitch end where the next starts, across drum tracks', async () => {
  const kit = (name, notes) => w => w.track('MDrumTrackEvent', name, [() => w.a.object('MMidiPartEvent', () => { w.place(0, 7680); w.midiPart(name, notes(w)) })])
  const bytes = cubaseProject(4, {}, w => {
    w.a.put(uint(2))
    kit('Kick', w => [() => w.note(0, 36, 100, 960)])(w)
    kit('Kick 2', w => [() => w.note(240, 36, 100, 60)])(w)
  })
  const { warnings, bytes: backing } = await importCubase('song.cpr', bytes)
  assert.ok(warnings.includes('Overlapping drum notes of one pitch end where the next one starts.'))
  importMidiSource(backing)
  const [, first, second] = backingTracks(backing)
  assert.equal(first.find(e => e[1] === 0x89)[0], 240)
  assert.equal(second.find(e => e[1] === 0x89)[0], 300)
})

test('refuses a project too large to convert, and values MIDI cannot write', async () => {
  const late = cubaseProject(4, {}, w => { w.a.put(uint(1)); w.track('MInstrumentTrackEvent', 'Keys', [() => w.a.object('MMidiPartEvent', () => { w.place(2 ** 30, 1920); w.midiPart('Late', [() => w.note(0, 60, 100, 480)]) })]) })
  await assert.rejects(importCubase('song.cpr', late), /places notes too late to convert/)
  const lateAudio = cubaseProject(4, {}, w => { w.a.put(uint(1)); w.track('MAudioTrackEvent', 'Vox', [() => w.audio(2 ** 30, second, 0, () => w.clip('A', 'a.wav'))]) })
  await assert.rejects(importCubase('song.cpr', lateAudio), /ends too late to convert/)
  // A ramp over a hundred thousand quarters stops where the music does.
  const quarters = 100000, seconds = 4 * quarters * Math.log(2) / 4
  const ramp = cubaseProject(4, { tempo: [[120, 0, 0, 0], [60, 480 * quarters, seconds * 4 / 4, 1]] }, w => { w.a.put(uint(1)); instrument(w, 'Keys', [() => w.note(0, 60, 100, 480)]) })
  const tempos = backingTracks((await importCubase('song.cpr', ramp)).bytes)[0].filter(e => e[2] === 0x51)
  assert.ok(tempos.length <= 64, String(tempos.length))
  const slow = cubaseProject(4, { tempo: [[3, 0, 0, 0]] }, w => { w.a.put(uint(1)); instrument(w, 'Keys', [() => w.note(0, 60, 100, 480)]) })
  await assert.rejects(importCubase('song.cpr', slow), /tempo of .* cannot be written as MIDI/)
  const wide = cubaseProject(4, { signatures: [[0, 300, 4]] }, w => { w.a.put(uint(1)); instrument(w, 'Keys', [() => w.note(0, 60, 100, 480)]) })
  await assert.rejects(importCubase('song.cpr', wide), /time signature cannot be written as MIDI/)
})
