// @vitest-environment jsdom

import { act, cleanup, render, waitFor } from '@testing-library/preact'
import { html } from 'htm/preact'
import { afterEach, expect, it, vi } from 'vitest'
import { OBSERVER_IDLE_TIMEOUT_HEADER } from '../../lib/observer-protocol'
import { MachineSpectator } from './machine-spectator'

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
  vi.useRealTimers()
  vi.unstubAllGlobals()
  apiGet.mockReset()
})

it('cancels a silent Play stream and reconnects after the server-advertised idle deadline', async () => {
  vi.useFakeTimers()
  const cancel = vi.fn()
  const body = new ReadableStream<Uint8Array>({
    start: controller => controller.enqueue(
      new TextEncoder().encode('event: play\ndata: {"change":"snapshot"}\n\n'),
    ),
    cancel,
  })
  const headers = { 'Content-Type': 'text/event-stream', [OBSERVER_IDLE_TIMEOUT_HEADER]: '300' }
  const fetchMock = vi.fn()
    .mockResolvedValueOnce(new Response(body, { headers }))
    .mockImplementationOnce(() => new Response(new ReadableStream<Uint8Array>(), { headers }))
  vi.stubGlobal('fetch', fetchMock)
  vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockReturnValue({
    createImageData: () => ({ data: new Uint8ClampedArray(4) }),
    putImageData: vi.fn(),
  } as unknown as CanvasRenderingContext2D)
  apiGet.mockResolvedValue({
    ok: true,
    value: { kind: 'changed', cursor: { count: 1, incarnation: 'worker-1' }, width: 1, height: 1, rgb: '/wAA' },
  })

  const view = render(html`<${MachineSpectator} machine="dos" epoch=${1} />`)
  await act(async () => { await vi.advanceTimersByTimeAsync(299) })
  expect(view.getByRole('status').textContent).toBe('실시간 관전')
  expect(cancel).not.toHaveBeenCalled()
  expect(fetchMock).toHaveBeenCalledTimes(1)

  await act(async () => { await vi.advanceTimersByTimeAsync(1) })
  expect(cancel).toHaveBeenCalledOnce()
  expect(view.getByRole('status').textContent).toContain('다시 연결하는 중')

  await act(async () => { await vi.advanceTimersByTimeAsync(1_000) })
  expect(fetchMock).toHaveBeenCalledTimes(2)
})

it.each(['dos', 'msx'] as const)('draws successive %s frames and closes on unmount', async (machine) => {
  let source!: ReadableStreamDefaultController<Uint8Array>
  const body = new ReadableStream<Uint8Array>({ start(controller) { source = controller } })
  const fetchMock = vi.fn(async (_url: string, _init: RequestInit) =>
    new Response(body, { headers: { 'Content-Type': 'text/event-stream' } }))
  vi.stubGlobal('fetch', fetchMock)
  const putImageData = vi.fn()
  vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockReturnValue({
    createImageData: () => ({ data: new Uint8ClampedArray(4) }),
    putImageData,
  } as unknown as CanvasRenderingContext2D)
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
  const view = render(html`<${MachineSpectator} machine=${machine} epoch=${1} />`)
  const push = (change: string) => source.enqueue(
    new TextEncoder().encode('event: play\ndata: ' + JSON.stringify({ change }) + '\n\n'),
  )
  await waitFor(() => expect(fetchMock).toHaveBeenCalledWith(
    '/api/v1/play/events?machine=' + machine, expect.objectContaining({ signal: expect.any(AbortSignal) }),
  ))
  push('snapshot')
  await waitFor(() => expect(putImageData).toHaveBeenCalledTimes(1))
  push('machine')
  await waitFor(() => expect(putImageData).toHaveBeenCalledTimes(2))
  expect(apiGet.mock.calls[1]?.[0]).toBe('/api/v1/lane-addons/live?source_kind=' + machine + '_capture&since=1&incarnation=worker-1')
  expect(Array.from(putImageData.mock.calls[0]?.[0].data ?? [])).toEqual([255, 0, 0, 255])
  expect(Array.from(putImageData.mock.calls[1]?.[0].data ?? [])).toEqual([0, 255, 0, 255])
  view.unmount()
  expect(fetchMock.mock.calls[0]?.[1].signal?.aborted).toBe(true)
})
