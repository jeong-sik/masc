import assert from 'node:assert/strict'
import test from 'node:test'
import { importMidiSource, midiSourceFromTracks, midiSourcePattern, tempoEvent } from '../midi-source.mjs'
import { describePerformance } from '../studio-performance.mjs'
import { comparePassage } from '../studio-web/song-comparison.mjs'
import { compositionAudition, passageMidi, transitionMidi } from '../studio-web/composition-audition.mjs'

const key = (tick, ...bytes) => ({ tick, kind: 'channel', bytes })
const end = tick => ({ tick, kind: 'meta', type: 0x2f, data: [] })
const note = (tick, pitch, duration) => ({ tick, pitch, duration, id: String(tick), velocity: 90 })
function project() {
  const midi = midiSourceFromTracks([[
    key(0, 0xc0, 27), key(0, 0x90, 76, 85), key(120, 0x80, 76, 0),
    key(1440, 0x90, 64, 85), key(2160, 0x80, 64, 0),
    key(2880, 0x90, 65, 85), key(3000, 0x80, 65, 0),
    { tick: 3840, kind: 'meta', type: 0x51, data: [6, 26, 128] }, end(5760),
  ]], { ppq: 480 })
  return { id: 'example', revision: 'r1', kind: 'midi', midi, ...describePerformance({ kind: 'midi' }, midi),
    parts: [{ id: 'low', name: 'Bass', program: 33, channel: 1, notes: [note(1920, 40, 1440)] }] }
}
const decode = bytes => midiSourcePattern(importMidiSource(bytes))
const notesOf = events => events.notes.map(n => [n.start, n.pitch, n.duration]).sort((a, b) => a[0] - b[0] || a[1] - b[1])

test('a transition sounds the preceding bar, the current draft and only the trial duration in the new tempo', async () => {
  const song = project(), lead = song.tracks[0]
  const track = { ...lead, notes: lead.notes.map(n => n.pitch === 65 ? { ...n, pitch: 67 } : n) }
  const draft = { tracks: [track], parts: song.parts }
  const before = structuredClone(draft)
  const trial = { ...note(3840, 69, 240), id: 'new:audition', channel: 0, port: 0 }
  const heard = decode(await transitionMidi(song, draft, track, trial, ['low']))
  assert.equal(heard.ticks, 2160)
  assert.deepEqual(notesOf(heard), [[0, 40, 1440], [0, 64, 240], [960, 67, 120], [1920, 69, 240]])
  assert.equal(heard.events.map(tempoEvent).find(t => t?.tick === 1920).value, 150)
  assert.deepEqual(draft, before)
  assert.deepEqual(song.tracks[0].notes.map(n => n.pitch), [76, 64, 65])
  await assert.rejects(transitionMidi(song, draft, track, { ...trial, pitch: 67, tick: 2880 }, []))
  assert.deepEqual(draft, before)
})

test('a transition cannot send the release of its trial to a different MIDI port', async () => {
  const midi = midiSourceFromTracks([[
    key(0, 0xc0, 27), key(0, 0x90, 76, 85), key(120, 0x80, 76, 0),
    { tick: 2040, kind: 'meta', type: 0x21, data: [1] }, end(3840),
  ]], { ppq: 480 })
  const song = { kind: 'midi', midi, ...describePerformance({ kind: 'midi' }, midi), parts: [] }
  const track = song.tracks[0]
  const trial = { ...note(1920, 69, 240), id: 'new:audition', channel: 0, port: 0 }
  await assert.rejects(transitionMidi(song, song, track, trial, []), /MIDI 포트/)
  const short = await transitionMidi(song, song, track, { ...trial, duration: 60 }, [])
  assert.deepEqual(notesOf(decode(short)), [[0, 76, 120], [1920, 69, 60]])
})

test('a comparison plays only the matched track of the other song at its own time resolution', async () => {
  const reference = project()
  const state = { song: { id: 'new', ppq: 960 }, track: { channel: 0, notes: [note(0, 60, 1440), note(2880, 61, 240)] },
    range: { startTick: 0, endTick: 3840 } }
  const result = await comparePassage(state, reference)
  assert.equal(result.kind, 'match')
  const range = { startTick: result.firstTick, endTick: result.endTick }
  const heard = decode(await passageMidi(reference, reference, range, [result.trackId]))
  assert.equal(heard.timing.ppq, 480)
  assert.deepEqual(notesOf(heard), [[0, 64, 720], [1440, 65, 120]])
  assert.equal(heard.ticks, 1560)
})

test('the last attack of a match lets the earlier voices ring out without playing the following phrase', async () => {
  const midi = midiSourceFromTracks([[
    key(0, 0x90, 64, 80), key(480, 0x90, 67, 80), key(600, 0x80, 67, 0),
    key(720, 0x90, 68, 80), key(840, 0x80, 68, 0), key(960, 0x80, 64, 0), end(1920),
  ]], { ppq: 480 })
  const reference = { id: 'older', kind: 'midi', midi, ...describePerformance({ kind: 'midi' }, midi), parts: [] }
  const state = { song: { id: 'recent', ppq: 480 }, track: { channel: 0, notes: [note(0, 64, 960), note(480, 67, 120)] },
    range: { startTick: 0, endTick: 1920 } }
  const result = await comparePassage(state, reference)
  const range = { startTick: result.firstTick, lastAttackTick: result.lastTick, endTick: result.endTick }
  const heard = decode(await passageMidi(reference, reference, range, [result.trackId]))
  assert.deepEqual(notesOf(heard), [[0, 64, 960], [480, 67, 120]])
  assert.deepEqual(heard.diagnostics, [])
})

test('an audition uses one player and an abort prevents another audition', () => {
  const lifetime = new AbortController(), plays = [], notices = []
  let players = 0, closed = 0, stopped = 0
  const audition = compositionAudition({ signal: lifetime.signal, createPlayer() {
    players++
    return { play: (make, wish, tick) => plays.push([make(), wish.repeat, tick]), stop() { stopped++ }, close() { closed++ } }
  } }, { pause() { audition.stop() }, status: text => notices.push(text), failed: assert.fail })
  audition.listen(() => 1, 'A')
  audition.listen(() => 2, 'B')
  audition.stop()
  lifetime.abort()
  audition.listen(() => 3, 'C')
  audition.close()
  assert.deepEqual(plays, [[1, null, 0], [2, null, 0]])
  assert.equal(players, 1)
  assert.equal(stopped, 2)
  assert.equal(closed, 1)
  assert.equal(notices.at(-1), '')
})
