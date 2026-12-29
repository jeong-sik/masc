import assert from 'node:assert/strict'
import test from 'node:test'
import { midiSourceFromTracks } from '../midi-source.mjs'
import { playbackBytes, playbackPreparation } from '../studio-web/playback.mjs'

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

test('a worker load failure completes each mix on the page and keeps validation in force', async () => {
  const source = midiSourceFromTracks([[{ kind: 'meta', tick: 480, type: 0x2f, data: [] }]], { ppq: 480 })
  const request = { doc: { kind: 'midi' }, source, edits: [], parts: [] }
  const { playback, workers } = player()
  const a = playback.make(request), longer = { ...request, lasts: 3840 }, b = playback.make(longer)
  workers[0].onerror(new Event('error'))
  assert.deepEqual(await a, await playbackBytes(request))
  assert.deepEqual(await b, await playbackBytes(longer))
  await assert.rejects(playback.make({ ...request, edits: null }), /list/)
  assert.ok(workers[0].stopped)
  assert.equal(workers.length, 1)
  playback.close()
  const blocked = playbackPreparation(() => { throw new Error('No workers') })
  assert.deepEqual(await blocked.make(request), await playbackBytes(request))
  blocked.close()
})
