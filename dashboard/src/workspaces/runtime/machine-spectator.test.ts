// @vitest-environment jsdom

import { act, cleanup, render, waitFor } from '@testing-library/preact'
import { html } from 'htm/preact'
import { afterEach, expect, it, vi } from 'vitest'
import { OBSERVER_IDLE_TIMEOUT_HEADER } from '../../lib/observer-protocol'
import { MachineSpectator, machineStreamSources } from './machine-spectator'

const { apiGet } = vi.hoisted(() => ({ apiGet: vi.fn() }))
vi.mock('../../core', () => ({ apiGet }))
vi.mock('../../core/auth', () => ({
  getSingleUserToken: () => 'fixture-token',
  isEpochCurrent: () => true,
  resolveWorkspaceUrl: (url: string) => url,
}))

afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
  vi.useRealTimers()
  apiGet.mockReset()
})

function capturePixels() {
  const putImageData = vi.fn()
  vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockReturnValue({
    createImageData: () => ({ data: new Uint8ClampedArray(4) }),
    putImageData,
  } as unknown as CanvasRenderingContext2D)
  return putImageData
}

it.each(machineStreamSources)('draws successive $id frames and closes on unmount', async (machine) => {
  let source!: ReadableStreamDefaultController<Uint8Array>
  const body = new ReadableStream<Uint8Array>({ start(controller) { source = controller } })
  const fetchMock = vi.fn(async (_url: string, _init: RequestInit) =>
    new Response(body, { headers: { 'Content-Type': 'text/event-stream' } }))
  vi.stubGlobal('fetch', fetchMock)
  const putImageData = capturePixels()
  apiGet.mockImplementation(async (_path, opts) => ({
    ok: true,
    value: opts.decode({
      state: 'changed',
      change_count: apiGet.mock.calls.length,
      incarnation: 'worker-1',
      screen: { format: 'rgb8', width: 1, height: 1,
        rgb_base64: apiGet.mock.calls.length === 1 ? '/wAA' : 'AP8A' },
    }),
  }))
  const view = render(html`<${MachineSpectator} source=${machine} epoch=${1} />`)
  const push = (change: string) => source.enqueue(
    new TextEncoder().encode('event: play\ndata: ' + JSON.stringify({ change }) + '\n\n'),
  )
  await waitFor(() => expect(fetchMock).toHaveBeenCalledWith(
    '/api/v1/play/events?machine=' + machine.id, expect.objectContaining({ signal: expect.any(AbortSignal) }),
  ))
  push('snapshot')
  await waitFor(() => expect(putImageData).toHaveBeenCalledTimes(1))
  push('machine')
  await waitFor(() => expect(putImageData).toHaveBeenCalledTimes(2))
  expect(apiGet.mock.calls[1]?.[0]).toBe('/api/v1/lane-addons/live?source_kind=' + machine.captureKind + '&since=1&incarnation=worker-1')
  expect(Array.from(putImageData.mock.calls[0]?.[0].data ?? [])).toEqual([255, 0, 0, 255])
  expect(Array.from(putImageData.mock.calls[1]?.[0].data ?? [])).toEqual([0, 255, 0, 255])
  view.unmount()
  expect(fetchMock.mock.calls[0]?.[1].signal?.aborted).toBe(true)
})

it('cancels a silent stream before reconnecting and resumes with the latest frame cursor', async () => {
  vi.useFakeTimers()
  const idleTimeoutMs = 30
  const payload = new TextEncoder().encode('event: play\ndata: {"change":"snapshot"}\n\n')
  const keepalive = new TextEncoder().encode(': ping\n\n')
  const cancel = vi.fn()
  let firstReader!: ReadableStreamDefaultController<Uint8Array>
  const firstBody = new ReadableStream<Uint8Array>({
    start(controller) {
      firstReader = controller
      controller.enqueue(payload)
    },
    cancel,
  })
  const nextBody = new ReadableStream<Uint8Array>({
    start(controller) { controller.enqueue(payload) },
  })
  const fetchMock = vi.fn(async () => new Response(nextBody, {
    headers: { 'Content-Type': 'text/event-stream', [OBSERVER_IDLE_TIMEOUT_HEADER]: String(idleTimeoutMs) },
  })).mockImplementationOnce(async () => new Response(firstBody, {
    headers: { 'Content-Type': 'text/event-stream', [OBSERVER_IDLE_TIMEOUT_HEADER]: String(idleTimeoutMs) },
  }))
  vi.stubGlobal('fetch', fetchMock)
  capturePixels()
  apiGet.mockResolvedValueOnce({
    ok: true,
    value: { kind: 'changed', cursor: { count: 1, incarnation: 'worker-1' }, width: 1, height: 1, rgb: '/wAA' },
  }).mockResolvedValueOnce({ ok: true, value: { kind: 'unchanged' } })

  const view = render(html`<${MachineSpectator} source=${machineStreamSources[0]} epoch=${1} />`)
  const advance = (ms: number) => act(async () => { await vi.advanceTimersByTimeAsync(ms) })
  const status = () => view.getByRole('status').textContent
  await advance(0)
  expect(status()).toBe('실시간 관전')

  await advance(idleTimeoutMs - 1)
  firstReader.enqueue(keepalive)
  await advance(idleTimeoutMs - 1)
  expect(cancel).not.toHaveBeenCalled()
  expect(status()).toBe('실시간 관전')

  await advance(1)
  expect(cancel).toHaveBeenCalledTimes(1)
  expect(firstBody.locked).toBe(false)
  expect(fetchMock).toHaveBeenCalledTimes(1)
  expect(status()).toContain('다시 연결하는 중')

  await advance(1_000)
  expect(fetchMock).toHaveBeenCalledTimes(2)
  expect(apiGet.mock.calls[1]?.[0]).toContain('since=1&incarnation=worker-1')
  expect(status()).toBe('실시간 관전')
})
