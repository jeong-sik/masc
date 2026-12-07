import { afterEach, describe, expect, it, vi } from 'vitest'
import { effect, signal } from '@preact/signals-react'
import { readSse } from './sse-reader'
const chunks = (values: Uint8Array[]) => new ReadableStream<Uint8Array>({ start(controller) { values.forEach(value => controller.enqueue(value)); controller.close() } })
afterEach(() => vi.useRealTimers())
describe('authenticated SSE framing', () => {
  it('preserves fragmented UTF-8, CRLF, multiline data and comments', async () => {
    const bytes = new TextEncoder().encode(': ping\r\nevent: draft\r\ndata: 한글 😀\r\ndata:  indented\r\n\r\nevent: ignored\ndata: next\n\n')
    const events: unknown[] = []
    await readSse(chunks(Array.from(bytes, byte => Uint8Array.of(byte))), (event, data) => events.push({ event, data }))
    expect(events).toEqual([{ event: 'draft', data: '한글 😀\n indented' }, { event: 'ignored', data: 'next' }])
  })
  it('discards truncated frames and decodes malformed UTF-8 with replacement', async () => {
    const events: string[] = []
    await readSse(chunks([new TextEncoder().encode('data: incomplete\n')]), (_, data) => events.push(data))
    expect(events).toEqual([])
    await readSse(chunks([new TextEncoder().encode('data: '), Uint8Array.of(0xff, 13, 13)]), (_, data) => events.push(data))
    expect(events).toEqual(['�'])
  })
  it('honors cursor resets, ignores NUL ids and only accepts decimal retry fields', async () => {
    const events: unknown[] = []
    const cursors: string[] = []
    const delays: number[] = []
    const bytes = new TextEncoder().encode('id:a\r\rid:b\0x\rdata:x\r\rid:\r\rretry: 20\rretry: 1.5\r')
    await readSse(chunks([bytes]), (event, data, id) => events.push({ event, data, id }), {
      onCursor: id => cursors.push(id),
      onRetry: delay => delays.push(delay),
    })
    expect(events).toEqual([{ event: 'message', data: 'x', id: null }])
    expect(cursors).toEqual(['a', ''])
    expect(delays).toEqual([20])
  })
  it('cancels the body after failed event validation', async () => {
    let cancelled = false
    const body = new ReadableStream<Uint8Array>({ start(controller) { controller.enqueue(new TextEncoder().encode('data: bad\n\n')) }, cancel() { cancelled = true } })
    await expect(readSse(body, () => { throw new Error('wrong document') })).rejects.toThrow('wrong document')
    expect(cancelled).toBe(true)
  })
  it('treats comments as traffic and cancels an idle connection', async () => {
    vi.useFakeTimers()
    let source!: ReadableStreamDefaultController<Uint8Array>
    const cancel = vi.fn()
    const body = new ReadableStream<Uint8Array>({ start(controller) { source = controller }, cancel })
    const result = readSse(body, vi.fn(), { idleTimeoutMs: 1000 }).then(() => null, error => error)
    await vi.advanceTimersByTimeAsync(900)
    source.enqueue(new TextEncoder().encode(': ping\n\n'))
    await vi.advanceTimersByTimeAsync(900)
    expect(cancel).not.toHaveBeenCalled()
    await vi.advanceTimersByTimeAsync(100)
    expect(await result).toEqual(expect.objectContaining({ message: 'observer stream idle timeout' }))
    expect(cancel).toHaveBeenCalledOnce()
  })

  it('reports an idle stream even if the underlying cancellation never settles', async () => {
    vi.useFakeTimers()
    const cancel = vi.fn(() => new Promise<void>(() => {}))
    const body = new ReadableStream<Uint8Array>({ cancel })
    const result = readSse(body, vi.fn(), { idleTimeoutMs: 1000 }).then(() => null, error => error)
    await vi.advanceTimersByTimeAsync(1000)
    expect(await result).toEqual(expect.objectContaining({ message: 'observer stream idle timeout' }))
    expect(cancel).toHaveBeenCalledOnce()
  })

  it('releases a cancelled quiet stream even if the source cancellation never settles', async () => {
    const cancel = vi.fn(() => new Promise<void>(() => {}))
    const body = new ReadableStream<Uint8Array>({ cancel })
    const controller = new AbortController()
    const result = readSse(body, vi.fn(), { signal: controller.signal }).then(() => null, error => error)
    controller.abort()
    expect(await result).toEqual(expect.objectContaining({ name: 'AbortError' }))
    expect(cancel).toHaveBeenCalledOnce()
    expect(body.locked).toBe(false)
  })

  it('coalesces signal updates across a multi-frame SSE chunk in one batch()', async () => {
    const seq = signal(0)
    let notifications = 0
    const dispose = effect(() => {
      void seq.value
      notifications += 1
    })
    const burst = Array.from({ length: 20 }, (_, i) => `event: delta\ndata: ${i + 1}\n\n`).join('')
    await readSse(chunks([new TextEncoder().encode(burst)]), (_event, data) => {
      seq.value = Number(data)
    })
    dispose()
    expect(seq.value).toBe(20)
    // 1 initial run + 1 batched chunk flush (NOT 20 separate renders!)
    expect(notifications).toBe(2)
  })
})
