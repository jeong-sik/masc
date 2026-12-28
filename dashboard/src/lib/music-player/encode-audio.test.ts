import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { encodeAudio } from './encode-audio'
import type { EncodeJob, EncodeReply } from './audio-codec'

class Encoder {
  static last: Encoder | null
  job?: EncodeJob
  terminate = vi.fn()
  onmessage?: (event: { data: EncodeReply }) => void
  onmessageerror?: () => void
  constructor() { Encoder.last = this }
  postMessage(job: EncodeJob) { this.job = job }
  send(data: EncodeReply) { this.onmessage?.({ data }) }
}
function current() {
  const worker = Encoder.last
  if (!worker) throw new Error('worker was not created')
  return worker
}
const input = new Blob(['synthetic'])
const target = { kind: 'flac', compression: 5 } as const
const run = (abort: AbortController, progress: (ratio: number) => void = vi.fn()) =>
  encodeAudio(input, target, abort.signal, progress)
beforeEach(() => {
  Encoder.last = null
  vi.stubGlobal('Worker', Encoder)
})
afterEach(() => { vi.unstubAllGlobals() })

it('terminates on cancellation and ignores late progress and output while a new worker runs', async () => {
  const controller = new AbortController(), progress = vi.fn()
  const first = run(controller, progress), worker = current()
  expect(worker.job?.wave).toBe(input)
  expect(worker.job?.format).toEqual(target)
  worker.send({ kind: 'progress', ratio: 0.2 })
  controller.abort()
  await expect(first).rejects.toMatchObject({ name: 'AbortError' })
  const nextProgress = vi.fn(), second = run(new AbortController(), nextProgress)
  worker.send({ kind: 'progress', ratio: 0.9 })
  worker.send({ kind: 'complete', blob: new Blob(['stale']) })
  expect(progress.mock.calls).toEqual([[0], [0.2]])
  expect(worker.terminate).toHaveBeenCalledOnce()
  const ready = new Blob(['done'])
  current().send({ kind: 'complete', blob: ready })
  expect(await second).toBe(ready)
  expect(nextProgress.mock.calls).toEqual([[0], [1]])
  expect(current().terminate).toHaveBeenCalledOnce()
})

it('starts no job if cancelled before or during its first progress notification', async () => {
  const owner = new AbortController()
  owner.abort()
  await expect(run(owner)).rejects.toMatchObject({ name: 'AbortError' })
  expect(Encoder.last).toBeNull()
  const other = new AbortController()
  await expect(run(other, vi.fn(() => other.abort()))).rejects.toMatchObject({ name: 'AbortError' })
  expect(current().job).toBeUndefined()
  expect(current().terminate).toHaveBeenCalledOnce()
})

it('closes a failed compressor and rejects empty or unreadable output', async () => {
  for (const fail of [
    (worker: Encoder) => worker.send({ kind: 'complete', blob: new Blob([]) }),
    (worker: Encoder) => worker.send({ kind: 'failed', message: 'failed' }),
    (worker: Encoder) => worker.onmessageerror?.(),
  ]) {
    const pending = run(new AbortController())
    fail(current())
    await expect(pending).rejects.toThrow()
    expect(current().terminate).toHaveBeenCalledOnce()
  }
})
