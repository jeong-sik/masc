import { expect, it, vi } from 'vitest'
import * as zip from 'fflate'
import { renderStems } from '../../../../tools/alphatex/studio-web/audio-stems.mjs'

const unpack = async blob => zip.unzipSync(new Uint8Array(await blob.arrayBuffer()))
const batch = options => renderStems({
  tracks: [{ id: 0, name: 'One' }, { id: 3, name: 'Two' }, { id: 5, name: 'Three' }],
  extension: 'wav', signal: new AbortController().signal, zip, ...options,
})
function deferred() {
  let resolve
  const promise = new Promise(done => { resolve = done })
  return { promise, resolve }
}

// A stereo impulse with different amounts of leading and trailing silence.
function pulse(frame) {
  const rate = 44100, channels = 2, stride = channels * 2, frames = 16
  const bytes = new Uint8Array(44 + frames * stride), header = new DataView(bytes.buffer)
  bytes.set(zip.strToU8('RIFF'))
  header.setUint32(4, bytes.length - 8, true)
  bytes.set(zip.strToU8('WAVEfmt '), 8)
  header.setUint32(16, 16, true)
  header.setUint16(20, 1, true)
  header.setUint16(22, channels, true)
  header.setUint32(24, rate, true)
  header.setUint32(28, stride * rate, true)
  header.setUint16(32, stride, true)
  header.setUint16(34, 16, true)
  bytes.set(zip.strToU8('data'), 36)
  header.setUint32(40, frames * stride, true)
  header.setInt16(44 + frame * stride, 123, true)
  header.setInt16(44 + frame * stride + 2, -456, true)
  return bytes
}

it('packs exact per-track sample positions in order, without materializing an entire input Blob', async () => {
  const tracks = [
    { id: 9, name: '../리드\\Guitar', notes: [42], title: 'session' },
    { id: 0, name: '베이스' }, { id: 'extra', name: '베이스' },
  ]
  const original = structuredClone(tracks), progress = [], streams = [], callbacks = []
  const frames = [8, 0, 12]
  let ended = false
  class Archive extends zip.Zip {
    end() { super.end(); ended = true }
  }
  const result = await batch({
    tracks, zip: { ...zip, Zip: Archive },
    progress: r => {
      if (r === 1) expect(ended).toBe(true)
      progress.push(r)
    },
    async render(track, i, notify) {
      expect(track).toEqual({ id: tracks[i].id, name: tracks[i].name })
      expect(streams).toHaveLength(i)
      expect(streams.every(stream => !stream.locked)).toBe(true)
      track.name = 'changed by renderer'
      if (i > 0) callbacks[i - 1](0.99)
      callbacks.push(notify)
      notify(0.5)
      notify(0.25)
      if (i === frames.length - 1) notify(1 - Number.EPSILON)
      notify(1)
      const data = pulse(frames[i])
      class Split extends Blob {
        async arrayBuffer() { throw new Error('Use the stream') }
        stream() {
          const stream = new ReadableStream({
            start(controller) {
              controller.enqueue(data.subarray(0, 51))
              controller.enqueue(data.subarray(51))
              controller.close()
            },
          })
          streams.push(stream)
          return stream
        }
      }
      return new Split([data], { type: 'audio/wav' })
    },
  })
  expect(tracks).toEqual(original)
  expect(result.type).toBe('application/zip')
  expect(streams.every(stream => !stream.locked)).toBe(true)
  expect(progress).toEqual([0, 0.5 / 3, 1 / 3, 1.5 / 3, 2 / 3, 2.5 / 3, 1])
  const files = await unpack(result)
  expect(Object.keys(files)).toEqual(['01-리드-Guitar.wav', '02-베이스.wav', '03-베이스.wav'])
  expect(Object.values(files)).toEqual(frames.map(frame => pulse(frame)))
})

it('keeps Unicode names distinct, flat and within one portable filename component', async () => {
  const names = ['..', '', 'e\u0301 🎸', 'NUL', 'A\u202eB:\u0000|C', '/root/../../drums', '🥁'.repeat(200)]
  const result = await batch({
    tracks: names.map((name, id) => ({ name, id })), extension: 'aiff',
    render: async ({ id }) => new Blob([Uint8Array.of(id)]),
  })
  const files = await unpack(result)
  const paths = Object.keys(files)
  expect(paths.slice(0, 4)).toEqual(['01-트랙.aiff', '02-트랙.aiff', '03-é 🎸.aiff', '04-NUL.aiff'])
  for (const [i, path] of paths.entries()) {
    expect(path).not.toMatch(/[\\/:*?"<>|\p{Cc}\p{Bidi_Control}\uFFFD]|\.\./u)
    expect(zip.strToU8(path).length).toBeLessThanOrEqual(255)
    expect(files[path]).toEqual(Uint8Array.of(i))
  }
  expect(paths.at(-1)).toMatch(/^07-🥁+\.aiff$/u)
})

it('stops two failed batches independently and keeps stale callbacks away from a retry', async () => {
  const failures = [], seen = [], late = [], progress = []
  class Archive extends zip.Zip {
    terminate() { failures.push(this); super.terminate() }
  }
  class Short extends Blob {
    stream() { return new Blob([Uint8Array.of(1)]).stream() }
  }
  const failed = new Error('codec stopped')
  const render = async (track, index, notify) => {
    seen.push(track.id)
    late.push(notify)
    if (!index) return new Blob([pulse(0)])
    if (!failures.length) throw failed
    return new Short([pulse(1)])
  }
  const run = () => batch({ zip: { ...zip, Zip: Archive }, render, progress: p => progress.push(p) })
  await expect(run()).rejects.toBe(failed)
  await expect(run()).rejects.toThrow(/끝까지/)
  expect(seen).toEqual([0, 3, 0, 3])
  expect(new Set(failures).size).toBe(2)
  expect(progress).not.toContain(1)
  const prior = [...progress]
  const file = await batch({
    extension: 'mp3', tracks: [{ id: 'x', name: 'Retry' }],
    render: async () => {
      for (const update of late) update(0.9)
      return new Blob([Uint8Array.of(9, 7)])
    },
  })
  expect(await unpack(file)).toEqual({ '01-Retry.mp3': Uint8Array.of(9, 7) })
  expect(progress).toEqual(prior)
})

it('cancels while the renderer is pending, without waiting for its stale result', async () => {
  const controller = new AbortController(), gate = deferred(), ready = deferred()
  const progress = []
  const render = vi.fn((_, index, update) => {
    if (!index) return new Blob([pulse(1)])
    ready.resolve(update)
    return gate.promise
  })
  const job = batch({ signal: controller.signal, progress: p => progress.push(p), render })
  const notify = await ready.promise
  controller.abort()
  await expect(job).rejects.toMatchObject({ name: 'AbortError' })
  const atCancel = [...progress]
  expect(atCancel).not.toContain(1)
  notify(0.9)
  gate.resolve(new Blob([pulse(2)]))
  await Promise.resolve()
  expect(progress).toEqual(atCancel)
  expect(render).toHaveBeenCalledTimes(2)
})

it('cancels and releases a blocked audio reader and stops before the next track', async () => {
  const controller = new AbortController(), reading = deferred(), cancel = vi.fn()
  let stream
  class Waiting extends Blob {
    stream() {
      stream = new ReadableStream({ pull() { reading.resolve() }, cancel })
      return stream
    }
  }
  const render = vi.fn(async () => new Waiting([pulse(0)]))
  const job = batch({ signal: controller.signal, render })
  await reading.promise
  expect(stream.locked).toBe(true)
  controller.abort()
  await expect(job).rejects.toMatchObject({ name: 'AbortError' })
  expect(stream.locked).toBe(false)
  expect(cancel).toHaveBeenCalledOnce()
  expect(render).toHaveBeenCalledOnce()
})

it('rejects an interrupted ZIP writer or missing directory, even when every renderer succeeds', async () => {
  const failed = new Error('archive stopped')
  class Fault extends zip.Zip {
    add(file) {
      if (file.filename === '02-Two.ogg') this.ondata(failed, null, false)
      else super.add(file)
    }
  }
  class Unfinished extends zip.Zip {
    end() {}
  }
  const render = vi.fn(async () => new Blob([Uint8Array.of(2)]))
  const run = Zip => batch({ extension: 'ogg', render, zip: { ...zip, Zip } })
  await expect(run(Fault)).rejects.toBe(failed)
  expect(render).toHaveBeenCalledTimes(2)
  await expect(run(Unfinished)).rejects.toThrow(/ZIP/)
})

it('refuses invalid plans and ZIP64 output before reading an oversized track', async () => {
  const controller = new AbortController()
  controller.abort()
  const render = vi.fn()
  await expect(batch({ render, signal: controller.signal })).rejects.toMatchObject({ name: 'AbortError' })
  await expect(batch({ render, tracks: [] })).rejects.toThrow()
  await expect(batch({ render, tracks: [{ name: 'Mix' }] })).rejects.toThrow()
  await expect(batch({ render, extension: '../wav' })).rejects.toThrow()
  await expect(batch({ render, tracks: Array(0x10000) })).rejects.toThrow(/ZIP64/)
  expect(render).not.toHaveBeenCalled()
  const read = vi.fn()
  class Large extends Blob {
    get size() { return 0xffff_ffff - 100 }
    stream() { read() }
  }
  const huge = vi.fn(async (_, index) => index ? new Large() : new Blob([pulse(1)]))
  await expect(batch({ render: huge, extension: 'flac' })).rejects.toThrow(/ZIP64/)
  expect(huge).toHaveBeenCalledTimes(2)
  expect(read).not.toHaveBeenCalled()
  for (const file of [new Blob(), new Uint8Array(1), null])
    await expect(batch({ render: async () => file })).rejects.toThrow(/오디오/)
})
