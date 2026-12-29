import assert from 'node:assert/strict'
import test from 'node:test'
import { editMidiSourceNotes, independentMidiTracks, midiSourceFromTracks } from '../midi-source.mjs'
import { playbackBytes, playbackMix, playbackPreparation } from '../studio-web/playback.mjs'

function player() {
  const messages = [], workers = []
  const playback = playbackPreparation(() => {
    const worker = {
      postMessage: message => messages.push(message),
      terminate() { this.stopped = true },
      reply(index, answer) { this.onmessage({ data: { id: messages[index].id, ...answer } }) },
    }
    workers.push(worker)
    return worker
  })
  return { messages, workers, playback }
}

test('mix and part answers are independent, including a rejected edit and a late reply after stop', async () => {
  const { playback, workers } = player()
  const mix = playback.make({ tracks: ['piano', 'bass'] })
  const part = playback.make({ tracks: ['bass'] })
  workers[0].reply(1, { bytes: Uint8Array.of(42) })
  workers[0].reply(0, { error: 'Invalid MIDI route' })
  await assert.rejects(mix, /Invalid MIDI route/)
  assert.deepEqual(await part, Uint8Array.of(42))
  const stale = playback.make({})
  playback.cancel()
  await assert.rejects(stale, { name: 'AbortError' })
  assert.ok(workers[0].stopped)
  const next = playback.make({})
  workers[0].reply(2, { bytes: Uint8Array.of(1) })
  workers[1].reply(3, { bytes: Uint8Array.of(2) })
  assert.deepEqual(await next, Uint8Array.of(2))
  const pending = playback.make({})
  playback.close()
  await assert.rejects(pending, { name: 'AbortError' })
  await assert.rejects(playback.make({}), { name: 'AbortError' })
  assert.ok(workers[1].stopped)
  assert.equal(workers.length, 2)
})

test('a failed worker falls back through replay and recovers on the next project', async t => {
  const warning = t.mock.method(console, 'warn', () => {})
  const request = example()
  const { playback, workers } = player()
  const a = playback.make(request), longer = { ...request, lasts: 3840 }, b = playback.make(longer)
  workers[0].onerror(new Event('error'))
  assert.deepEqual(await a, await playbackBytes(request))
  assert.deepEqual(await b, await playbackBytes(longer))
  playback.cancel()
  const edited = { ...request, edits: [{ kind: 'change', id: '1:1', pitch: 61 }] }
  assert.deepEqual(await playback.make(edited), await playbackBytes(edited))
  await assert.rejects(playback.make({ ...request, edits: null }), /list/)
  assert.ok(workers[0].stopped)
  assert.equal(workers.length, 1)
  assert.equal(warning.mock.callCount(), 1)
  playback.reset()
  const other = example(64)
  const recovered = playback.make(other)
  const expected = await playbackBytes(other)
  assert.equal(workers.length, 2)
  workers[0].onerror(new Event('error'))
  workers[0].reply(2, { bytes: Uint8Array.of(1) })
  workers[1].reply(2, { bytes: expected })
  assert.deepEqual(await recovered, expected)
  assert.equal(warning.mock.callCount(), 1)
  playback.close()
  const blocked = playbackPreparation(() => { throw new Error('No workers') })
  assert.deepEqual(await blocked.make(request), await playbackBytes(request))
  assert.deepEqual(await blocked.make(longer), await playbackBytes(longer))
  assert.equal(warning.mock.callCount(), 2)
  blocked.reset()
  assert.deepEqual(await blocked.make(other), expected)
  assert.equal(warning.mock.callCount(), 3)
  blocked.close()
})

test('stopping an idle worker keeps it for the same score, opening a project drops it', async () => {
  const { playback, workers } = player()
  const first = playback.make({})
  workers[0].reply(0, { bytes: Uint8Array.of(1) })
  await first
  playback.cancel()
  assert.ok(!workers[0].stopped)
  playback.reset()
  assert.ok(workers[0].stopped)
  const next = playback.make({})
  workers[1].reply(1, { bytes: Uint8Array.of(2) })
  assert.deepEqual(await next, Uint8Array.of(2))
  playback.close()
})

const end = { kind: 'meta', tick: 960, type: 0x2f, data: [] }
const channel = (tick, ...bytes) => ({ kind: 'channel', tick, bytes })
function example(key = 60) {
  const source = midiSourceFromTracks([
    [{ kind: 'meta', tick: 0, type: 0x51, data: [7, 161, 32] }, end],
    [channel(0, 0xb0, 7, 80), channel(0, 0x90, key, 90), channel(240, 0x90, key, 0),
      channel(240, 0xb0, 64, 127), channel(240, 0x90, key, 70), channel(480, 0x80, key, 12), end],
    [channel(0, 0x91, 48, 72), channel(240, 0x81, 48, 32), end],
  ], { ppq: 480 })
  return { doc: { kind: 'midi' }, source, parts: [], tracks: ['track-1-0', 'track-2-1'], edits: [], lasts: 960 }
}

test('the worker can transfer the full mix, change two tracks, undo, save and open a different source', async () => {
  const mix = playbackMix(), request = example()
  const a = { kind: 'change', id: '1:1', pitch: 65, tick: 120, duration: 120 }
  const b = { kind: 'change', id: '2:0', tick: 240, duration: 960, velocity: 85 }
  const encoded = independentMidiTracks()
  const bytes = encoded(request.source, [a, b], 960, () => true)
  assert.deepEqual(bytes, await playbackBytes({ ...request, edits: [a, b] }))
  const saved = editMidiSourceNotes(request.source, [{ ...a, start: a.tick }])
  for (const changes of [
    {}, { edits: [a, b] }, { edits: [b] }, {}, { edits: [a, { ...a, pitch: 67 }] },
    { source: saved }, { source: saved, edits: [b] },
    { edits: [{ kind: 'remove', id: a.id }] }, { tracks: ['track-1-0'] }, { tracks: [] },
    { sounds: { 'track-2-1': { program: 35, level: 80 } } }, { lasts: 1920 },
    { parts: [{ id: 'part', name: 'Part', channel: 2, notes: [] }], tracks: [...request.tracks, 'part'] },
    { doc: { kind: 'midi', sheet: { endTick: 960, clock: { moves: [], tempos: [{ tick: 0, bpm: 90 }], meters: [] } } } },
    example(63), {},
  ]) {
    const next = { ...request, ...changes }
    const result = await mix(structuredClone(next))
    assert.deepEqual(structuredClone(result, { transfer: [result.buffer] }), await playbackBytes(next))
  }
})

test('a partial final bar keeps the edited first track, silent tail and longer notes on other tracks', async () => {
  const request = example(), encoded = independentMidiTracks()
  const source = midiSourceFromTracks([
    [channel(0, 0x90, 60, 90), channel(240, 0x80, 60, 5), end],
    [channel(0, 0x91, 48, 90), channel(240, 0x81, 48, 5), end],
  ], { ppq: 480 })
  const first = { kind: 'change', id: '0:0', pitch: 63, duration: 480 }
  const long = { kind: 'change', id: '1:0', duration: 2400 }
  const tracks = ['track-0-0', 'track-1-1']
  for (const [lasts, edits] of [[1920, []], [1920, [first]], [1920, [long]], [1920, [first, long]],
    [1920, []], [3840, [long]], [960, []], [1920, [{ ...first, duration: 2880 }]]]) {
    for (const audible of [tracks, [tracks[1]], tracks]) {
      const actual = encoded(source, edits, lasts, index => audible.includes(tracks[index]))
      assert.deepEqual(actual, await playbackBytes({ ...request, tracks: audible, source, lasts, edits }))
    }
  }
})

test('solo and mute keep other channels, controllers and the silent tail through edits and undo', async () => {
  const source = midiSourceFromTracks([
    [channel(0, 0x90, 60, 90), channel(0, 0x9f, 48, 78), channel(60, 0xb0, 64, 127),
      channel(90, 0xaf, 48, 12), channel(120, 0x90, 60, 0), channel(240, 0x8f, 48, 4),
      { kind: 'sysex', tick: 480, status: 0xf0, data: [1, 0xf7] }, end],
    [channel(0, 0x91, 60, 90), channel(120, 0x81, 60, 8), channel(240, 0xc1, 32),
      { kind: 'meta', tick: 240, type: 0x51, data: [7, 161, 32] }, end],
  ], { ppq: 480 })
  const a = 'track-0-0', b = 'track-0-15', c = 'track-1-1'
  const first = { kind: 'change', id: '0:0', pitch: 61, duration: 360 }
  const long = { kind: 'change', id: '1:0', duration: 2400 }
  const encode = independentMidiTracks()
  for (const edits of [[], [first], [long], [first, long], []]) {
    for (const tracks of [[a, b, c], [b, c], [b], [c], [], [a], [a, c], [a, b], [], [a, b, c]]) {
      const audible = (track, channel) => tracks.includes('track-' + track + '-' + channel)
      const lasts = tracks.includes(c) ? 1920 : 960
      const actual = encode(source, edits, lasts, audible)
      const expected = await playbackBytes({ doc: { kind: 'midi' }, source, parts: [], tracks, edits, lasts })
      assert.deepEqual(structuredClone(actual, { transfer: [actual.buffer] }), expected)
    }
  }
})

test('ambiguous routes keep their note releases and invalid edits still fail after a successful mix', async () => {
  const request = example(), mix = playbackMix(), encoded = independentMidiTracks()
  await mix(request)
  for (const extra of [[], [{ kind: 'meta', tick: 0, type: 0x21, data: [1] }]]) {
    const source = midiSourceFromTracks([
      [...extra, channel(0, 0x90, 60, 90), end],
      [...extra, channel(240, 0x80, 60, 5), end],
    ], { ppq: 480 })
    const next = { ...request, source, tracks: ['track-0-0'], edits: [{ kind: 'change', id: '0:' + extra.length, pitch: 61 }] }
    assert.equal(encoded(source, next.edits, 960, () => true), undefined)
    assert.deepEqual(await mix(next), await playbackBytes(next))
  }
  await mix(request)
  for (const invalid of [
    { source: { ...request.source, name: '' } }, { source: { ...request.source, orders: null } },
    { edits: [{ kind: 'change', id: '2:0', pitch: 128 }] }, { edits: [{ kind: 'change', id: '1:0', pitch: 61 }] },
    { edits: [{ kind: 'change', id: '1:1', duration: 720 }] }, { tracks: [null] },
    { edits: [{ kind: 'change', id: '1:1', duration: 720 }], tracks: ['track-2-1'] },
  ]) {
    const next = { ...request, ...invalid }
    const error = await playbackBytes(next).catch(e => e)
    assert.ok(error instanceof Error)
    await assert.rejects(mix(next), { message: error.message })
  }
  assert.deepEqual(await mix(request), await playbackBytes(request))
})
