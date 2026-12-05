import test from 'node:test'
import assert from 'node:assert/strict'
import { mkdtemp, readdir, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { importMidiSource } from '../midi-source.mjs'
import { importCubase } from '../studio-cubase.mjs'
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
function backingTracks(bytes) {
  const tracks = []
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
  assert.deepEqual(noteOns(keys).map(e => [e[0], e[1], e[2], e[3]]), [[1920, 0x90, 60, 100], [2400, 0x90, 64, 1]])
  assert.deepEqual(noteOns(layer).map(e => [e[0], e[1], e[2]]), [[2160, 0x91, 60]])
  assert.deepEqual(noteOns(kit).map(e => [e[0], e[1], e[2]]), [[0, 0x99, 36]])
  // 2400.4 + 100.2 ends at 2500.6, the nearest whole tick 2501.
  assert.equal(keys.find(e => e[1] === 0x80 && e[2] === 64)[0], 2501)
})

test('a tempo ramp plays as sixteenth steps that last as long as the ramp', async () => {
  // 120 BPM at tick 0, ramping evenly in beats to 60 BPM at tick 1920: the
  // four beats take 4 ln 2 seconds. The first track's list holds the tempo.
  const seconds = 4 * Math.log(2)
  const bytes = cubaseProject(4, { tempo: [[120, 0, 0, 0], [60, 1920, seconds, 1]] }, w => { w.a.put(uint(1)); w.track('MAudioTrackEvent', 'Vox', []) })
  const { warnings, bytes: backing } = await importCubase('ramp.cpr', bytes)
  assert.deepEqual(warnings, ['Tempo ramps play as a step every sixteenth note.'])
  const tempos = backingTracks(backing)[0].filter(e => e[2] === 0x51).map(([tick, , , d]) => [tick, (d[0] << 16) | (d[1] << 8) | d[2]])
  assert.deepEqual(tempos.map(t => t[0]), [...Array.from({ length: 16 }, (_, i) => i * 120), 1920])
  const total = tempos.slice(0, 16).reduce((sum, [, micros]) => sum + micros * 120 / 480 / 1e6, 0)
  assert.ok(Math.abs(total - seconds) < 1e-4, String(total))
  assert.equal(tempos.at(-1)[1], 1e6)
})

test('the arrangement summary keeps what MIDI cannot hold', async () => {
  const bytes = cubaseProject(4, {}, w => {
    w.a.put(uint(2))
    w.track('MAudioTrackEvent', 'Vox', [
      () => w.audio(1920, 2 * second, second / 2, () => w.clip('Take', 'take.wav'),
        { name: 'Lead', volume: 0.5, color: 2, muted: true, fadeIn: [[0, 0], [second / 4, 1]] }),
    ], 'MListNode', { color: 8 })
    w.track('MMarkerTrackEvent', 'Markers', [() => w.marker('MMarkerEvent', 'Chorus', 1, 3840, 0)])
  })
  const { arrangement } = await importCubase('song.cpr', bytes)
  assert.deepEqual(arrangement.tracks[0], {
    index: 0, name: 'Vox', kind: 'Audio', depth: 0, color: '#30cccc',
    events: [{ index: 0, type: 'audio', start_tick: 1920, muted: true, end_tick: 3840, name: 'Lead', clip: 'Take', file: 'take.wav',
      offset_s: 0.5, volume_db: -6.02, fade_in_s: 0.25, fade_out_s: 0, color: '#e5ba3b' }],
  })
  assert.equal(arrangement.tracks[1].color, '#929395')
  assert.deepEqual(arrangement.markers, [{ start_tick: 3840, name: 'Chorus' }])
  assert.deepEqual(arrangement.complete, { track_list: true, timeline: true })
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

test('refuses a file that is not a Cubase project, and a Cubase import into another kind', async t => {
  const root = await library(t)
  await assert.rejects(studioCommand(root, { op: 'import', name: 'song.cpr', data: Buffer.from('not a project').toString('base64') }),
    { studioCode: 'invalid' })
  const phrase = await studioCommand(root, { op: 'new', title: 'Sketch' })
  const cpr = cubaseProject(4, {}, w => { w.a.put(uint(0)) })
  await assert.rejects(studioCommand(root, { op: 'reimport', id: phrase.id, revision: phrase.revision, name: 'song.cpr', data: cpr.toString('base64') }),
    { studioCode: 'invalid' })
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
  assert.equal(first.op, 'import')
  const made = await studioCommand(root, first)
  const second = await studioRequest(entry, { projectRoot: root })
  assert.deepEqual([second.op, second.id, second.revision], ['reimport', made.id, made.revision])
  const again = await studioCommand(root, second)
  assert.deepEqual([again.id, (await studioCommand(root, { op: 'list' })).projects.length], [made.id, 1])
})
