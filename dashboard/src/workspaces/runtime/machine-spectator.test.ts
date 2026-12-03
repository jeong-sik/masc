// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/preact'
import { html } from 'htm/preact'
import { afterEach, expect, it, vi } from 'vitest'
import { setObserverSseInstanceId } from '../../core/observer'
import { OBSERVER_IDLE_TIMEOUT_HEADER, OBSERVER_INSTANCE_HEADER } from '../../lib/observer-protocol'
import { MachineSpectator, machineKey, machineStreamSources, type MachineStreamSource } from './machine-spectator'

const post = vi.hoisted(() => vi.fn())
vi.mock('../../api/core', () => ({ post }))

vi.mock('../../core/auth', () => ({
  authSession: { peek: () => ({ kind: 'signed_in', role: 'admin' }) },
  canAccessMemberWorkspace: () => true,
  isEpochCurrent: () => true,
  resolveWorkspaceUrl: (url: string) => url,
}))

vi.mock('../../core/observer', async () => {
  const { signal } = await import('@preact/signals')
  const observerSseInstanceId = signal<string | null>(null)
  return {
    observerSseInstanceId,
    getObserverSseInstanceId: () => observerSseInstanceId.peek(),
    setObserverSseInstanceId: (instance: string | null) => { observerSseInstanceId.value = instance },
  }
})

afterEach(() => {
  cleanup()
  setObserverSseInstanceId(null)
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
  vi.useRealTimers()
  post.mockReset()
})

// jsdom has no image decoder. The stand-in keeps the PNG byte length so a test
// can tell which publication was drawn.
function capturePixels() {
  const drawImage = vi.fn()
  vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockReturnValue({
    drawImage,
  } as unknown as CanvasRenderingContext2D)
  vi.stubGlobal('createImageBitmap', async (blob: Blob) => ({ width: 1, height: 1, bytes: blob.size, close() {} }))
  return drawImage
}

const red = btoa('red')
const green = btoa('green')

const encoder = new TextEncoder()
const fixtureInstance = 'native.fixture'

function machineStream({ idleTimeoutMs, instance = fixtureInstance }: {
  idleTimeoutMs?: number; instance?: string | null
} = {}) {
  let source!: ReadableStreamDefaultController<Uint8Array>
  const cancel = vi.fn()
  const body = new ReadableStream<Uint8Array>({
    start(controller) { source = controller },
    cancel,
  })
  const headers = new Headers({ 'Content-Type': 'text/event-stream' })
  if (instance !== null) headers.set(OBSERVER_INSTANCE_HEADER, instance)
  if (idleTimeoutMs !== undefined) headers.set(OBSERVER_IDLE_TIMEOUT_HEADER, String(idleTimeoutMs))
  const send = (line: string) => source.enqueue(encoder.encode(line))
  return {
    body,
    cancel,
    close() { source.close() },
    response: new Response(body, { headers }),
    send,
    push(event: string, data: unknown) { send('event: ' + event + '\ndata: ' + JSON.stringify(data) + '\n\n') },
  }
}

function frame(source: MachineStreamSource, png: string, count: number) {
  return {
    source_kind: source.captureKind, state: 'changed', change_count: count, incarnation: 'worker-1',
    screen: { format: 'png', width: 1, height: 1, png_base64: png },
  }
}

it.each(machineStreamSources)('draws successive $id frames from one request and closes on unmount', async (machine) => {
  const stream = machineStream()
  setObserverSseInstanceId(fixtureInstance)
  const fetchMock = vi.fn<typeof fetch>().mockResolvedValue(stream.response)
  vi.stubGlobal('fetch', fetchMock)
  const drawImage = capturePixels()
  const view = render(html`<${MachineSpectator} source=${machine} epoch=${1} />`)
  const canvas = view.getByLabelText(machine.label + ' 실시간 화면') as HTMLCanvasElement
  await waitFor(() => expect(fetchMock).toHaveBeenCalledWith(
    '/api/v1/machines/stream?machine=' + machine.id,
    expect.objectContaining({
      signal: expect.any(AbortSignal), credentials: 'same-origin', headers: {
        Accept: 'text/event-stream', [OBSERVER_INSTANCE_HEADER]: fixtureInstance,
      },
    }),
  ))
  stream.push('play', { change: 'snapshot' })
  stream.push('machine_frame', frame(machine, red, 1))
  await waitFor(() => expect(drawImage).toHaveBeenCalledTimes(1))
  expect(canvas.hidden).toBe(false)

  stream.push('unavailable', {})
  await waitFor(() => expect(canvas.hidden).toBe(true))
  stream.push('machine_frame', frame(machine, green, 2))
  await waitFor(() => expect(drawImage).toHaveBeenCalledTimes(2))
  expect(drawImage.mock.calls.map(call => call[0].bytes)).toEqual([3, 5])
  expect(canvas.hidden).toBe(false)

  stream.push('machine_frame', { source_kind: machine.captureKind, state: 'no_machine' })
  await waitFor(() => expect(canvas.hidden).toBe(true))
  expect(view.getByRole('status').textContent).toBe('현재 실행 중인 머신이 없습니다.')
  expect(fetchMock).toHaveBeenCalledTimes(1)
  view.unmount()
  expect(fetchMock.mock.calls[0]?.[1]?.signal?.aborted).toBe(true)
  expect(stream.cancel).toHaveBeenCalledTimes(1)
})

it('closes the decoded bitmap when a frame cannot be drawn', async () => {
  const machine = machineStreamSources[0]
  const stream = machineStream()
  const close = vi.fn()
  setObserverSseInstanceId(fixtureInstance)
  vi.stubGlobal('fetch', vi.fn<typeof fetch>().mockResolvedValue(stream.response))
  const drawImage = capturePixels()
  drawImage.mockImplementationOnce(() => { throw new Error('draw failed') })
  vi.stubGlobal('createImageBitmap', async () => ({ width: 1, height: 1, close }))
  const view = render(html`<${MachineSpectator} source=${machine} epoch=${1} />`)
  stream.push('machine_frame', frame(machine, red, 1))

  await waitFor(() => expect(view.getByRole('status').textContent).toBe('화면을 읽지 못했습니다.'))
  expect(close).toHaveBeenCalledTimes(1)
})

it('closes a frame that finishes decoding after the stream disconnects', async () => {
  const machine = machineStreamSources[0]
  const stream = machineStream()
  const close = vi.fn()
  const bitmap = { width: 1, height: 1, close }
  let finishDecode!: (value: typeof bitmap) => void
  setObserverSseInstanceId(fixtureInstance)
  vi.stubGlobal('fetch', vi.fn<typeof fetch>().mockResolvedValue(stream.response))
  const drawImage = capturePixels()
  const decode = vi.fn(() => new Promise<typeof bitmap>(resolve => { finishDecode = resolve }))
  vi.stubGlobal('createImageBitmap', decode)
  const view = render(html`<${MachineSpectator} source=${machine} epoch=${1} />`)
  stream.push('machine_frame', frame(machine, red, 1))
  await waitFor(() => expect(decode).toHaveBeenCalledTimes(1))

  stream.close()
  await waitFor(() => expect(view.getByRole('status').textContent).toContain('다시 연결하는 중'))
  await act(async () => finishDecode(bitmap))
  expect(drawImage).not.toHaveBeenCalled()
  expect(close).toHaveBeenCalledTimes(1)
  expect(view.getByRole('status').textContent).toContain('다시 연결하는 중')
})

it('cancels a silent stream and keeps the last frame until the new stream publishes', async () => {
  vi.useFakeTimers()
  const idleTimeoutMs = 30
  const machine = machineStreamSources[0]
  const first = machineStream({ idleTimeoutMs })
  const next = machineStream({ idleTimeoutMs })
  first.push('machine_frame', frame(machine, red, 1))
  const fetchMock = vi.fn<typeof fetch>().mockResolvedValueOnce(first.response).mockResolvedValueOnce(next.response)
  vi.stubGlobal('fetch', fetchMock)
  const drawImage = capturePixels()

  const view = render(html`<${MachineSpectator} source=${machine} epoch=${1} />`)
  const canvas = view.getByLabelText(machine.label + ' 실시간 화면') as HTMLCanvasElement
  const advance = (ms: number) => act(async () => { await vi.advanceTimersByTimeAsync(ms) })
  const status = () => view.getByRole('status').textContent
  await advance(0)
  expect(status()).toBe('실시간 관전')

  await advance(idleTimeoutMs - 1)
  first.send(': ping\n\n')
  await advance(idleTimeoutMs - 1)
  expect(first.cancel).not.toHaveBeenCalled()
  expect(status()).toBe('실시간 관전')

  await advance(1)
  expect(first.cancel).toHaveBeenCalledTimes(1)
  expect(first.body.locked).toBe(false)
  expect(fetchMock).toHaveBeenCalledTimes(1)
  expect(status()).toContain('다시 연결하는 중')
  expect(canvas.hidden).toBe(false)

  await advance(1_000)
  expect(fetchMock).toHaveBeenCalledTimes(2)
  expect(fetchMock.mock.calls[0]?.[1]?.headers).not.toHaveProperty(OBSERVER_INSTANCE_HEADER)
  expect(fetchMock.mock.calls[1]?.[1]?.headers).toHaveProperty([OBSERVER_INSTANCE_HEADER], fixtureInstance)
  expect(drawImage).toHaveBeenCalledTimes(1)
  next.push('machine_frame', frame(machine, green, 3))
  await advance(0)
  expect(drawImage).toHaveBeenCalledTimes(2)
  expect(status()).toBe('실시간 관전')
})

it('cancels a late response after switching sources and rejects a foreign frame', async () => {
  const [dos, msx] = machineStreamSources
  let completeDos!: (response: Response) => void
  const old = machineStream()
  const active = machineStream()
  const fetchMock = vi.fn<typeof fetch>()
    .mockImplementationOnce(() => new Promise(resolve => { completeDos = resolve }))
    .mockResolvedValueOnce(active.response)
  vi.stubGlobal('fetch', fetchMock)
  const drawImage = capturePixels()
  const view = render(html`<${MachineSpectator} key=${dos.id} source=${dos} epoch=${1} />`)
  await waitFor(() => expect(fetchMock).toHaveBeenCalledTimes(1))
  view.rerender(html`<${MachineSpectator} key=${msx.id} source=${msx} epoch=${1} />`)
  await waitFor(() => expect(fetchMock).toHaveBeenCalledTimes(2))
  expect(view.queryByLabelText('DOS 실시간 화면')).toBeNull()
  expect(fetchMock.mock.calls[0]?.[1]?.signal?.aborted).toBe(true)

  old.push('machine_frame', frame(dos, red, 1))
  completeDos(old.response)
  await waitFor(() => expect(old.cancel).toHaveBeenCalledTimes(1))
  active.push('machine_frame', frame(msx, green, 1))
  await waitFor(() => expect(drawImage).toHaveBeenCalledTimes(1))
  expect(drawImage.mock.calls[0]?.[0].bytes).toBe(5)

  active.push('machine_frame', frame(dos, red, 2))
  await waitFor(() => expect(active.cancel).toHaveBeenCalledTimes(1))
  expect(drawImage).toHaveBeenCalledTimes(1)
  expect(view.getByRole('status').textContent).toContain('다시 연결하는 중')
})

it.each(['replacement.workspace', null])('stops after EOF when the response authority changes to %s', async (replacement) => {
  vi.useFakeTimers()
  const machine = machineStreamSources[0]
  const first = machineStream()
  const foreign = machineStream({ instance: replacement })
  first.push('machine_frame', frame(machine, red, 1))
  foreign.push('machine_frame', frame(machine, green, 2))
  const fetchMock = vi.fn<typeof fetch>().mockResolvedValueOnce(first.response).mockResolvedValueOnce(foreign.response)
  vi.stubGlobal('fetch', fetchMock)
  const drawImage = capturePixels()
  const view = render(html`<${MachineSpectator} source=${machine} epoch=${1} />`)
  const canvas = view.getByLabelText(machine.label + ' 실시간 화면') as HTMLCanvasElement
  const advance = (ms: number) => act(async () => { await vi.advanceTimersByTimeAsync(ms) })
  await advance(0)
  expect(drawImage).toHaveBeenCalledTimes(1)
  expect(canvas.hidden).toBe(false)

  first.close()
  await advance(1_000)
  expect(fetchMock.mock.calls[1]?.[1]?.headers).toHaveProperty([OBSERVER_INSTANCE_HEADER], fixtureInstance)
  expect(foreign.cancel).toHaveBeenCalledTimes(1)
  expect(drawImage).toHaveBeenCalledTimes(1)
  expect(canvas.hidden).toBe(true)
  expect(canvas.width).toBe(0)
  expect(view.getByRole('status').textContent).toContain('관전을 다시 여세요')
  await advance(30_000)
  expect(fetchMock).toHaveBeenCalledTimes(2)
})

it('keeps the current stream through an observer gap but stops if the shared workspace changes', async () => {
  const machine = machineStreamSources[0]
  const stream = machineStream()
  setObserverSseInstanceId(fixtureInstance)
  stream.push('machine_frame', frame(machine, red, 1))
  const fetchMock = vi.fn<typeof fetch>().mockResolvedValue(stream.response)
  vi.stubGlobal('fetch', fetchMock)
  const drawImage = capturePixels()
  const view = render(html`<${MachineSpectator} source=${machine} epoch=${1} />`)
  const canvas = view.getByLabelText(machine.label + ' 실시간 화면') as HTMLCanvasElement
  await waitFor(() => expect(drawImage).toHaveBeenCalledTimes(1))

  act(() => setObserverSseInstanceId(null))
  expect(canvas.hidden).toBe(false)
  expect(stream.cancel).not.toHaveBeenCalled()
  act(() => setObserverSseInstanceId('replacement.workspace'))
  await waitFor(() => expect(stream.cancel).toHaveBeenCalledTimes(1))
  expect(canvas.hidden).toBe(true)
  expect(view.getByRole('status').textContent).toContain('관전을 다시 여세요')
  expect(fetchMock).toHaveBeenCalledTimes(1)
})

it('requires reopening if the server refuses the expected workspace', async () => {
  vi.useFakeTimers()
  setObserverSseInstanceId(fixtureInstance)
  const fetchMock = vi.fn<typeof fetch>().mockResolvedValue(new Response(null, { status: 409 }))
  vi.stubGlobal('fetch', fetchMock)
  const drawImage = capturePixels()
  const view = render(html`<${MachineSpectator} source=${machineStreamSources[0]} epoch=${1} />`)
  await act(async () => { await vi.advanceTimersByTimeAsync(30_000) })
  expect(fetchMock.mock.calls[0]?.[1]?.headers).toHaveProperty([OBSERVER_INSTANCE_HEADER], fixtureInstance)
  expect(view.getByRole('status').textContent).toContain('관전을 다시 여세요')
  expect(drawImage).not.toHaveBeenCalled()
  expect(fetchMock).toHaveBeenCalledTimes(1)
})

it.each(machineStreamSources)('sends keys typed on the $id screen to the shared machine', async (machine) => {
  const stream = machineStream()
  setObserverSseInstanceId(fixtureInstance)
  stream.push('machine_frame', frame(machine, red, 1))
  vi.stubGlobal('fetch', vi.fn<typeof fetch>().mockResolvedValue(stream.response))
  const drawImage = capturePixels()
  post.mockResolvedValueOnce({ ok: true }).mockRejectedValueOnce(new Error('다른 사람이 조작 중입니다'))
  const view = render(html`<${MachineSpectator} source=${machine} epoch=${1} />`)
  await waitFor(() => expect(drawImage).toHaveBeenCalledTimes(1))
  const canvas = view.getByLabelText(machine.label + ' 실시간 화면')

  fireEvent.keyDown(canvas, { key: 'ArrowUp' })
  await waitFor(() => expect(post).toHaveBeenCalledWith('/api/v1/' + machine.id + '/press', { keys: ['up'] }))
  await waitFor(() => expect(view.container.textContent).toContain('up 전달됨'))
  fireEvent.click(view.getByText('Enter'))
  await waitFor(() => expect(view.container.textContent).toContain('return 실패: 다른 사람이 조작 중입니다'))
  expect(post).toHaveBeenCalledTimes(2)
})

it('leaves browser shortcuts and unknown keys alone', () => {
  const plain = { ctrlKey: false, metaKey: false, altKey: false }
  expect(machineKey({ ...plain, key: 'y' })).toBe('y')
  expect(machineKey({ ...plain, key: ' ' })).toBe('space')
  expect(machineKey({ ...plain, key: 'Tab' })).toBeNull()
  expect(machineKey({ ...plain, key: 'r', metaKey: true })).toBeNull()
})
