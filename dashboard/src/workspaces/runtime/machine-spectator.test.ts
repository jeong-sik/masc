// @vitest-environment jsdom

import { act, cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { html } from '../../lib/html'
import { afterEach, beforeEach, expect, it, onTestFinished, vi } from 'vitest'
import { authSession, bumpSessionEpoch, currentSessionEpoch, registerWorkspaceTargets } from '../../core/auth'
import { setObserverSseInstanceId } from '../../core/observer'
import { OBSERVER_IDLE_TIMEOUT_HEADER, OBSERVER_INSTANCE_HEADER } from '../../lib/observer-protocol'
import { makeSignedInSession } from '../../test-support/auth-session'
import type { KeyMove } from './machine-held-keys'
import { newKeyboard } from './machine-keyboard'
import { MachineSpectator, machineKey, machineStreamSources, type MachineStreamSource } from './machine-spectator'

const observerFrames = vi.hoisted(() => new Set<(frame: { data: unknown }) => void>())

vi.mock('../../core/observer', async () => {
  const { signal } = await import('@preact/signals-react')
  const observerSseInstanceId = signal<string | null>(null)
  return {
    observerSseInstanceId,
    getObserverSseInstanceId: () => observerSseInstanceId.peek(),
    setObserverSseInstanceId: (instance: string | null) => { observerSseInstanceId.value = instance },
    subscribeObserverFrames: (listener: (frame: { data: unknown }) => void) => {
      observerFrames.add(listener)
      return () => { observerFrames.delete(listener) }
    },
  }
})

beforeEach(() => {
  registerWorkspaceTargets([])
  authSession.value = makeSignedInSession()
})

afterEach(() => {
  cleanup()
  shownPictures.clear()
  setObserverSseInstanceId(null)
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
  vi.useRealTimers()
})

// jsdom has no image decoder. The stand-in keeps the picture's byte length so
// a test can tell which publication was drawn.
function capturePixels() {
  const drawImage = vi.fn()
  vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockReturnValue({
    drawImage,
  } as unknown as CanvasRenderingContext2D)
  vi.stubGlobal('createImageBitmap', async (blob: Blob) => ({ width: 1, height: 1, bytes: blob.size, close() {} }))
  return drawImage
}

const red = 'red'
const green = 'green'

// The screen route answers each machine's current picture as image/png
// (#49804). Announcing a frame below makes its picture current.
const screenPath = '/api/v1/lane-addons/live/screen.png?source_kind='
const shownPictures = new Map<string, string>()
const png = (body: string) => new Response(body, { headers: { 'Content-Type': 'image/png' } })

// DOS reads its controller holder after each drawn frame.
const seatPath = '/api/v1/play/seat'
const seatOf = (controller: string | null) => {
  const turn = controller === null ? 'nobody' : controller === 'operator' ? 'you' : 'another'
  return { name: 'operator', machine: true, controller, turn, can_move: turn !== 'another', saves_name: null, connected: true }
}
const json = (body: unknown) => new Response(JSON.stringify(body), { headers: { 'Content-Type': 'application/json' } })

// Stream and input requests go to [requests]; screen reads go to [screen] and
// seat reads to [seat], so a test counts and orders the first kind on their own.
function stubFetch(requests: typeof fetch,
  screen: (kind: string) => Response = kind => png(shownPictures.get(kind) ?? ''),
  seat: () => Response = () => json(seatOf(null))) {
  const screenFetch = vi.fn<typeof fetch>(async (input) => {
    const url = String(input)
    return screen(url.slice(url.indexOf(screenPath) + screenPath.length))
  })
  const seatFetch = vi.fn<typeof fetch>(async () => seat())
  vi.stubGlobal('fetch', ((input, init) => String(input).includes(screenPath)
    ? screenFetch(input, init)
    : String(input).includes(seatPath) ? seatFetch(input, init) : requests(input, init)) satisfies typeof fetch)
  return screenFetch
}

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

function frame(source: MachineStreamSource, picture: string, count: number) {
  shownPictures.set(source.captureKind, picture)
  return {
    source_kind: source.captureKind, state: 'changed', change_count: count, incarnation: 'worker-1',
    screen: { format: 'png', width: 1, height: 1, png: { uri: 'lane-png:' + picture, sha256: picture } },
    sound: { kind: 'off' },
  }
}

it.each(machineStreamSources)('draws successive $id frames from one request and closes on unmount', async (machine) => {
  const stream = machineStream()
  setObserverSseInstanceId(fixtureInstance)
  const fetchMock = vi.fn<typeof fetch>().mockResolvedValue(stream.response)
  const screenFetch = stubFetch(fetchMock)
  const drawImage = capturePixels()
  const view = render(html`<${MachineSpectator} source=${machine} epoch=${currentSessionEpoch()} />`)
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
  expect(screenFetch).toHaveBeenCalledWith(screenPath + machine.captureKind, expect.objectContaining({
    signal: expect.any(AbortSignal), credentials: 'same-origin', cache: 'no-store',
  }))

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

it('says why the screen is unavailable when the server names a reason', async () => {
  const machine = machineStreamSources[0]
  const stream = machineStream()
  setObserverSseInstanceId(fixtureInstance)
  const fetchMock = vi.fn<typeof fetch>().mockResolvedValue(stream.response)
  stubFetch(fetchMock)
  const view = render(html`<${MachineSpectator} source=${machine} epoch=${currentSessionEpoch()} />`)
  await waitFor(() => expect(fetchMock).toHaveBeenCalledTimes(1))

  stream.push('unavailable', {})
  await waitFor(() => expect(view.getByRole('status').textContent).toBe('현재 화면을 받아올 수 없습니다.'))
  stream.push('unavailable', { detail: 'machine screen reference must be a png' })
  await waitFor(() => expect(view.getByRole('status').textContent)
    .toBe('현재 화면을 받아올 수 없습니다. machine screen reference must be a png'))
  stream.push('unavailable', { detail: 42 })
  await waitFor(() => expect(view.getByRole('status').textContent).toBe('현재 화면을 받아올 수 없습니다.'))
  view.unmount()
})

it('closes the decoded bitmap when a frame cannot be drawn', async () => {
  const machine = machineStreamSources[0]
  const stream = machineStream()
  const close = vi.fn()
  setObserverSseInstanceId(fixtureInstance)
  stubFetch(vi.fn<typeof fetch>().mockResolvedValue(stream.response))
  const drawImage = capturePixels()
  drawImage.mockImplementationOnce(() => { throw new Error('draw failed') })
  vi.stubGlobal('createImageBitmap', async () => ({ width: 1, height: 1, close }))
  const view = render(html`<${MachineSpectator} source=${machine} epoch=${currentSessionEpoch()} />`)
  stream.push('machine_frame', frame(machine, red, 1))

  await waitFor(() => expect(view.getByRole('status').textContent).toBe('화면을 읽지 못했습니다.'))
  expect(close).toHaveBeenCalledTimes(1)
})

it.each([
  ['a refused screen read', () => Response.json({ error: 'no worker' }, { status: 503 })],
  ['a picture that is not image/png', () => new Response('red', { headers: { 'Content-Type': 'application/json' } })],
])('does not draw %s', async (_name, answer) => {
  const machine = machineStreamSources[0]
  const stream = machineStream()
  setObserverSseInstanceId(fixtureInstance)
  stubFetch(vi.fn<typeof fetch>().mockResolvedValue(stream.response), answer)
  const drawImage = capturePixels()
  const view = render(html`<${MachineSpectator} source=${machine} epoch=${currentSessionEpoch()} />`)
  stream.push('machine_frame', frame(machine, red, 1))

  await waitFor(() => expect(view.getByRole('status').textContent).toBe('화면을 읽지 못했습니다.'))
  expect(drawImage).not.toHaveBeenCalled()
  expect((view.getByLabelText(machine.label + ' 실시간 화면') as HTMLCanvasElement).hidden).toBe(true)
})

it('closes a frame that finishes decoding after the stream disconnects', async () => {
  const machine = machineStreamSources[0]
  const stream = machineStream()
  const close = vi.fn()
  const bitmap = { width: 1, height: 1, close }
  let finishDecode!: (value: typeof bitmap) => void
  setObserverSseInstanceId(fixtureInstance)
  stubFetch(vi.fn<typeof fetch>().mockResolvedValue(stream.response))
  const drawImage = capturePixels()
  const decode = vi.fn(() => new Promise<typeof bitmap>(resolve => { finishDecode = resolve }))
  vi.stubGlobal('createImageBitmap', decode)
  const view = render(html`<${MachineSpectator} source=${machine} epoch=${currentSessionEpoch()} />`)
  stream.push('machine_frame', frame(machine, red, 1))
  await waitFor(() => expect(decode).toHaveBeenCalledTimes(1))

  stream.close()
  await waitFor(() => expect(view.getByRole('status').textContent).toContain('다시 연결하는 중'))
  await act(async () => finishDecode(bitmap))
  expect(drawImage).not.toHaveBeenCalled()
  expect(close).toHaveBeenCalledTimes(1)
  expect(view.getByRole('status').textContent).toContain('다시 연결하는 중')
})

it('retains the last frame but only sends keys after the new stream publishes', async () => {
  vi.useFakeTimers()
  const idleTimeoutMs = 30
  const machine = machineStreamSources[0]
  const first = machineStream({ idleTimeoutMs })
  const next = machineStream()
  first.push('machine_frame', frame(machine, red, 1))
  const fetchMock = vi.fn<typeof fetch>()
    .mockResolvedValueOnce(first.response)
    .mockResolvedValueOnce(Response.json({}))
    .mockResolvedValueOnce(next.response)
    .mockResolvedValueOnce(Response.json({}))
  stubFetch(fetchMock)
  const drawImage = capturePixels()

  const view = render(html`<${MachineSpectator} source=${machine} epoch=${currentSessionEpoch()} />`)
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
  const enter = view.getByRole('button', { name: 'Enter' }) as HTMLButtonElement
  fireEvent.keyDown(canvas, { key: 'ArrowUp' })
  fireEvent.click(enter)
  await advance(0)
  expect(fetchMock).toHaveBeenCalledTimes(1)
  expect(enter.disabled).toBe(true)

  fireEvent.click(view.getByRole('button', { name: '컨트롤러 놓기' }))
  await advance(0)
  expect(fetchMock).toHaveBeenNthCalledWith(2, '/api/v1/dos/pass', expect.objectContaining({ method: 'POST' }))

  await advance(1_000)
  expect(fetchMock).toHaveBeenCalledTimes(3)
  expect(fetchMock.mock.calls[0]?.[1]?.headers).not.toHaveProperty(OBSERVER_INSTANCE_HEADER)
  expect(fetchMock.mock.calls[2]?.[1]?.headers).toHaveProperty([OBSERVER_INSTANCE_HEADER], fixtureInstance)
  expect(drawImage).toHaveBeenCalledTimes(1)
  fireEvent.keyDown(canvas, { key: 'ArrowUp' })
  await advance(0)
  expect(fetchMock).toHaveBeenCalledTimes(3)
  expect(enter.disabled).toBe(true)

  next.push('machine_frame', frame(machine, green, 3))
  await advance(0)
  expect(drawImage).toHaveBeenCalledTimes(2)
  expect(status()).toBe('실시간 관전')
  expect(enter.disabled).toBe(false)
  fireEvent.keyDown(canvas, { key: 'ArrowUp' })
  await advance(0)
  expect(fetchMock).toHaveBeenNthCalledWith(4, '/api/v1/dos/press', expect.objectContaining({
    method: 'POST', body: JSON.stringify({ keys: ['up'] }),
  }))
})

it('cancels a late response after switching sources and rejects a foreign frame', async () => {
  const [dos, msx] = machineStreamSources
  let completeDos!: (response: Response) => void
  const old = machineStream()
  const active = machineStream()
  const fetchMock = vi.fn<typeof fetch>()
    .mockImplementationOnce(() => new Promise(resolve => { completeDos = resolve }))
    .mockResolvedValueOnce(active.response)
  stubFetch(fetchMock)
  const drawImage = capturePixels()
  const view = render(html`<${MachineSpectator} key=${dos.id} source=${dos} epoch=${currentSessionEpoch()} />`)
  await waitFor(() => expect(fetchMock).toHaveBeenCalledTimes(1))
  view.rerender(html`<${MachineSpectator} key=${msx.id} source=${msx} epoch=${currentSessionEpoch()} />`)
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
  stubFetch(fetchMock)
  const drawImage = capturePixels()
  const view = render(html`<${MachineSpectator} source=${machine} epoch=${currentSessionEpoch()} />`)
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
  stubFetch(fetchMock)
  const drawImage = capturePixels()
  const view = render(html`<${MachineSpectator} source=${machine} epoch=${currentSessionEpoch()} />`)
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
  stubFetch(fetchMock)
  const drawImage = capturePixels()
  const view = render(html`<${MachineSpectator} source=${machineStreamSources[0]} epoch=${currentSessionEpoch()} />`)
  await act(async () => { await vi.advanceTimersByTimeAsync(30_000) })
  expect(fetchMock.mock.calls[0]?.[1]?.headers).toHaveProperty([OBSERVER_INSTANCE_HEADER], fixtureInstance)
  expect(view.getByRole('status').textContent).toContain('관전을 다시 여세요')
  expect(drawImage).not.toHaveBeenCalled()
  expect(fetchMock).toHaveBeenCalledTimes(1)
})

it('sends DOS input to the workspace showing the stream', async () => {
  const machine = machineStreamSources[0]
  registerWorkspaceTargets([{ id: 'alpha', label: 'Alpha', baseUrl: '/ws/alpha' }])
  const stream = machineStream()
  setObserverSseInstanceId(fixtureInstance)
  stream.push('machine_frame', frame(machine, red, 1))
  const fetchMock = vi.fn<typeof fetch>()
    .mockResolvedValueOnce(stream.response)
    .mockResolvedValueOnce(dosTook(1))
    .mockResolvedValueOnce(Response.json({ ok: false, effect_disposition: 'proven_pre_effect', error: '다른 사람이 조작 중입니다' }, { status: 400 }))
    .mockResolvedValueOnce(releasedController())
  const screenFetch = stubFetch(fetchMock)
  const drawImage = capturePixels()
  const view = render(html`<${MachineSpectator} source=${machine} epoch=${currentSessionEpoch()} />`)
  await waitFor(() => expect(drawImage).toHaveBeenCalledTimes(1))
  expect(screenFetch).toHaveBeenCalledWith('/ws/alpha' + screenPath + machine.captureKind, expect.anything())
  const canvas = view.getByLabelText(machine.label + ' 실시간 화면')
  const pressUrl = '/ws/alpha/api/v1/' + machine.id + '/press'
  expect(fetchMock).toHaveBeenNthCalledWith(1,
    '/ws/alpha/api/v1/machines/stream?machine=' + machine.id, expect.anything())

  fireEvent.keyDown(canvas, { key: 'ArrowUp' })
  expect(fetchMock).toHaveBeenNthCalledWith(2, pressUrl, expect.objectContaining({
    method: 'POST', body: JSON.stringify({ keys: ['up'] }),
  }))
  await waitFor(() => expect(view.container.textContent).toContain('up 전달됨'))
  fireEvent.click(view.getByText('Enter'))
  expect(fetchMock).toHaveBeenNthCalledWith(3, pressUrl, expect.objectContaining({
    method: 'POST', body: JSON.stringify({ keys: ['return'] }),
  }))
  await waitFor(() => expect(view.container.textContent).toContain('return 실패: 다른 사람이 조작 중입니다'))

  fireEvent.click(view.getByText('컨트롤러 놓기'))
  expect(fetchMock).toHaveBeenNthCalledWith(4, '/ws/alpha/api/v1/dos/pass', expect.objectContaining({
    method: 'POST', body: JSON.stringify({}),
  }))
  await waitFor(() => expect(view.container.textContent).toContain('컨트롤러 놓기 전달됨'))
})

// An MSX on screen that answers every press at once, unless [answers] holds it. Time moves only in [pass].
const liveMsx = () => liveHeld(machineStreamSources[1])

// A gamepad somebody has in their hands: what it gives is read at each look.
function connectGamepad() {
  const buttons = Array.from({ length: 17 }, () => ({ pressed: false }))
  Object.defineProperty(navigator, 'getGamepads', {
    configurable: true, value: () => [{ mapping: 'standard', axes: [0, 0, 0, 0], buttons }, null],
  })
  onTestFinished(() => { Reflect.deleteProperty(navigator, 'getGamepads') })
  const press = (pressed: boolean, ...indices: number[]) => {
    for (const index of indices) buttons[index] = { pressed }
  }
  return { press }
}

// A machine whose program watches the keys.
async function liveHeld(machine: MachineStreamSource,
  padLayout: () => Response | Promise<Response> = () => Response.json({ code: 'no_layout' }, { status: 404 })) {
  vi.useFakeTimers()
  registerWorkspaceTargets([{ id: 'alpha', label: 'Alpha', baseUrl: '/ws/alpha' }])
  const stream = machineStream()
  setObserverSseInstanceId(fixtureInstance)
  const first = frame(machine, red, 1)
  stream.push('machine_frame', machine.id === 'dos' ? { ...first, watches_keys: true } : first)
  const moves: (KeyMove & { hold_id?: string })[] = []
  let answer = Promise.resolve()
  let loseReply = false
  let mismatch = false
  let cleanup: ((id: string) => Response | Promise<Response>) | undefined
  const answers = {
    mismatchNext: () => { mismatch = true },
    onRelease: (answer: (id: string) => Response | Promise<Response>) => { cleanup = answer },
    release: () => {},
    hold: () => { answer = new Promise(resolve => { answers.release = resolve }) },
    loseNext: () => { loseReply = true },
  }
  stubFetch(async (input, init) => {
    if (String(input).endsWith('/api/v1/play/pad')) return padLayout()
    if (String(input) !== '/ws/alpha/api/v1/' + machine.id + '/press') return stream.response
    const move = JSON.parse(String(init?.body)) as KeyMove & { hold_id?: string }
    moves.push(move)
    await answer
    if (loseReply) {
      loseReply = false
      throw new Error('lost reply')
    }
    if (move.keys.length === 0) {
      if (cleanup) return cleanup(move.hold_id!)
      return Response.json({ ok: true, data: {
        hold_id: move.hold_id, steps_run: 0, keys_pressed: 0, unsaved: [], autosave: { saved: true },
      } })
    }
    const hold_id = mismatch ? 'another' : move.hold_id
    mismatch = false
    return machine.id === 'dos' ? dosTook(move.keys.length, hold_id) : Response.json({ ok: true })
  })
  capturePixels()
  const view = render(html`<${MachineSpectator} source=${machine} epoch=${currentSessionEpoch()} />`)
  // In small steps, so an answer is read at the time it came.
  const pass = (ms: number) => act(async () => {
    for (let at = 0; at < ms; at += 10) await vi.advanceTimersByTimeAsync(10)
  })
  await pass(50)
  const canvas = view.getByLabelText(machine.label + ' 실시간 화면')
  // The frames a key was down in, and whether the last call let it go.
  const held = () => moves.reduce((sum, move) => sum + move.hold_frames, 0)
  const isUp = () => { const last = moves.at(-1); return last !== undefined && last.frames > last.hold_frames }
  return { view, canvas, stream, moves, pass, held, isUp, answers }
}

it('keeps an MSX key down for as long as a person holds it', async () => {
  const { view, canvas, moves, pass, held, isUp } = await liveMsx()
  const right = { key: 'ArrowRight', code: 'ArrowRight' }
  fireEvent.keyDown(canvas, right)
  await pass(500)
  fireEvent.keyDown(canvas, { ...right, repeat: true })
  await pass(500)
  expect(moves.every(move => move.keys.join() === 'right' && move.hold_frames === move.frames)).toBe(true)
  expect(view.container.textContent).toContain('right 누르는 중')

  fireEvent.keyUp(canvas, right)
  await pass(50)
  expect(isUp()).toBe(true)
  expect(held()).toBeGreaterThanOrEqual(57)
  expect(held()).toBeLessThanOrEqual(63)
  expect(view.container.textContent).toContain('right 전달됨')
  const sent = moves.length
  await pass(1_000)
  expect(moves).toHaveLength(sent)
})

it.each(['unmount', 'failed release'])('ends only a sent DOS hold after %s', async reason => {
  const { view, canvas, moves, answers, pass } = await liveHeld(machineStreamSources[0])
  const key = { key: 'ArrowRight', code: 'ArrowRight' }
  answers.hold()
  fireEvent.keyDown(canvas, key)
  await pass(30)
  expect(moves).toHaveLength(1)
  const hold_id = moves[0]!.hold_id
  expect(hold_id).toBeTruthy()
  if (reason === 'unmount') {
    view.unmount()
    expect(moves).toHaveLength(1)
    answers.release()
  } else {
    answers.release()
    await pass(10)
    answers.loseNext()
    fireEvent.keyUp(canvas, key)
  }
  await pass(300)
  expect(moves.at(-1)).toEqual({ keys: [], hold_id })
  expect(moves).toHaveLength(reason === 'unmount' ? 2 : 3)
})

it.each(['id', 'steps', 'status', 'save'] as const)('stops a mismatched hold and checks the release %s', async why => {
  const { view, canvas, moves, answers, pass } = await liveHeld(machineStreamSources[0])
  answers.mismatchNext()
  answers.onRelease(id => Response.json({ ok: true, data: {
    hold_id: why === 'id' ? 'old' : id, steps_run: why === 'steps' ? 1 : 0,
    keys_pressed: 0, unsaved: [], autosave: { saved: why !== 'save' },
  } }, { status: why === 'status' ? 202 : 200 }))
  fireEvent.keyDown(canvas, { key: 'ArrowRight', code: 'ArrowRight' })
  await pass(300)
  expect(moves).toHaveLength(2)
  expect(moves[1]).toEqual({ keys: [], hold_id: moves[0]!.hold_id })
  expect(view.container.textContent).not.toContain('right 전달됨')
  expect(view.container.textContent).toContain(why === 'save' ? '키 해제 후 저장 실패' : '키 해제 결과 미확인')
})

it('does not append a late warning from another hold to a subsequent input', async () => {
  const { view, canvas, moves, answers, pass } = await liveHeld(machineStreamSources[0])
  let release!: (response: Response) => void
  answers.mismatchNext()
  answers.onRelease(() => new Promise(resolve => { release = resolve }))
  fireEvent.keyDown(canvas, { key: 'ArrowRight', code: 'ArrowRight' })
  await pass(100)
  expect(moves).toHaveLength(2)
  const key = { key: 'ArrowLeft', code: 'ArrowLeft' }
  fireEvent.keyDown(canvas, key)
  fireEvent.keyUp(canvas, key)
  await pass(200)
  expect(view.container.textContent).toContain('left 전달됨')
  await act(async () => { release(Response.json({ ok: true })) })
  expect(view.container.textContent).not.toContain('키 해제 결과 미확인')
})

it.each(['offline', 'new session'])('leaves a named DOS hold to expire when cleanup cannot arrive (%s)', async reason => {
  const { view, canvas, moves, answers, pass } = await liveHeld(machineStreamSources[0])
  fireEvent.keyDown(canvas, { key: 'ArrowRight', code: 'ArrowRight' })
  await pass(30)
  const hold_id = moves[0]!.hold_id
  expect(hold_id).toBeTruthy()
  if (reason === 'offline') answers.loseNext()
  else bumpSessionEpoch()
  view.unmount()
  await pass(300)
  expect(moves.slice(1)).toEqual(reason === 'offline' ? [{ keys: [], hold_id }] : [])
})

it('plays the machine whose screen has the focus with a gamepad', async () => {
  const { press } = connectGamepad()
  const { canvas, moves, pass, isUp } = await liveMsx()
  const [south, right] = [0, 15]
  press(true, right)
  await pass(100)
  press(false, right)
  await pass(50)
  expect(moves).toEqual([])

  act(() => { canvas.focus() })
  press(true, right)
  await pass(300)
  press(true, south)
  await pass(200)
  press(false, south, right)
  await pass(50)
  const chords = [...new Set(moves.map(move => move.keys.join('+')))]
  expect(chords).toEqual(['right', 'right+space+trigger_a'])
  expect(isUp()).toBe(true)

  // The focus leaves the screen while a button is down.
  press(true, right)
  await pass(200)
  expect(isUp()).toBe(false)
  act(() => { canvas.blur() })
  await pass(50)
  expect(isUp()).toBe(true)
  const sent = moves.length
  await pass(500)
  expect(moves).toHaveLength(sent)
})

it('plays a DOS program with the gamepad layout it has', async () => {
  const { press } = connectGamepad()
  const layout = { saves_name: 'game', source: 'workspace', buttons: [
    { button: 'BTN_SOUTH', keys: ['0', 'return'], label: '끝' }, { button: 'BTN_EAST', keys: ['space'], label: '뛰기' },
  ] }
  const { canvas, moves, pass, isUp } = await liveHeld(machineStreamSources[0], () => Response.json(layout))
  act(() => { canvas.focus() })
  await pass(50)
  // Two keys on one button are typed once, however long it is down.
  press(true, 0)
  await pass(300)
  press(false, 0)
  await pass(50)
  expect(moves).toEqual([expect.objectContaining({ keys: ['0', 'return'], sequence: true })])
  press(true, 1)
  await pass(300)
  press(false, 1)
  await pass(50)
  expect(new Set(moves.slice(1).map(move => move.keys.join('+')))).toEqual(new Set(['space']))
  expect(moves.slice(1).reduce((sum, move) => sum + move.hold_frames, 0)).toBeGreaterThanOrEqual(15)
  expect(isUp()).toBe(true)
})

it('plays with the newest gamepad layout of the program on the screen, whichever read answers last', async () => {
  const { press } = connectGamepad()
  const dos = machineStreamSources[0]
  const layoutOf = (key: string) => Response.json({ buttons: [{ button: 'BTN_SOUTH', keys: [key] }] })
  const reads: Array<(answer: Response) => void> = []
  const { canvas, stream, moves, pass } = await liveHeld(dos, () => new Promise<Response>(resolve => { reads.push(resolve) }))
  const pressSouth = async () => {
    press(true, 0)
    await pass(50)
    press(false, 0)
    await pass(50)
    return moves.at(-1)?.keys
  }
  act(() => { canvas.focus() })
  await pass(50)
  // Another program is loaded before the read for the first one is answered.
  stream.push('machine_frame', { ...frame(dos, green, 2), incarnation: 'worker-2', watches_keys: true })
  await pass(50)
  expect(reads).toHaveLength(2)
  reads[1]?.(layoutOf('space'))
  await pass(20)
  reads[0]?.(layoutOf('esc'))
  await pass(20)
  expect(await pressSouth()).toEqual(['space'])

  // Somebody changes the layout, and the screen that has the focus is clicked
  // twice. The first of the two reads answers last, with what it found then.
  fireEvent.pointerDown(canvas)
  await pass(50)
  fireEvent.pointerDown(canvas)
  await pass(50)
  expect(reads).toHaveLength(4)
  reads[3]?.(layoutOf('return'))
  await pass(20)
  reads[2]?.(layoutOf('esc'))
  await pass(20)
  expect(await pressSouth()).toEqual(['return'])
})

it('does not play a machine with a gamepad while another window has the focus', async () => {
  const { press } = connectGamepad()
  const { canvas, moves, pass } = await liveMsx()
  act(() => { canvas.focus() })
  const away = vi.spyOn(document, 'hasFocus').mockReturnValue(false)
  onTestFinished(() => { away.mockRestore() })
  press(true, 0)
  await pass(200)
  // Coming back with the button still down is not a press either.
  away.mockReturnValue(true)
  await pass(200)
  expect(document.activeElement).toBe(canvas)
  expect(moves).toEqual([])
  press(false, 0)
  await pass(50)
  press(true, 0)
  await pass(50)
  expect(moves[0]?.keys).toEqual(['space', 'trigger_a'])
})

it('says why a gamepad layout cannot be read, and reads it again', async () => {
  const { press } = connectGamepad()
  let layout = () => Response.json({ error: '배치 3번째 줄: 모르는 키' }, { status: 500 })
  const { view, canvas, moves, pass } = await liveHeld(machineStreamSources[0], () => layout())
  act(() => { canvas.focus() })
  await pass(3000)
  press(true, 0)
  await pass(50)
  expect(view.container.textContent).toContain('배치 3번째 줄: 모르는 키')
  expect(moves).toEqual([])
  layout = () => Response.json({ buttons: [{ button: 'BTN_SOUTH', keys: ['space'] }] })
  press(false, 0)
  act(() => { canvas.blur() })
  act(() => { canvas.focus() })
  await pass(50)
  press(true, 0)
  await pass(50)
  expect(moves[0]?.keys).toEqual(['space'])
})

it('holds a key for a DOS program that watches the keys, and types for one that waits for characters', async () => {
  const dos = machineStreamSources[0]
  const { view, canvas, stream, moves, pass, held, isUp } = await liveHeld(dos)
  const right = { key: 'ArrowRight', code: 'ArrowRight' }
  fireEvent.keyDown(canvas, right)
  await pass(500)
  expect(moves.every(move => move.keys.join() === 'right' && move.hold_frames === move.frames)).toBe(true)
  expect(view.container.textContent).toContain('right 누르는 중')
  fireEvent.keyUp(canvas, right)
  await pass(50)
  expect(isUp()).toBe(true)
  expect(held()).toBeGreaterThanOrEqual(27)
  expect(held()).toBeLessThanOrEqual(33)

  // Shift is a key of its own there, alone and with another one.
  const grabbing = moves.length
  fireEvent.keyDown(canvas, { key: 'Shift', code: 'ShiftLeft', shiftKey: true })
  await pass(300)
  fireEvent.keyDown(canvas, { key: 'ArrowUp', code: 'ArrowUp', shiftKey: true })
  await pass(300)
  fireEvent.keyUp(canvas, { key: 'ArrowUp', code: 'ArrowUp', shiftKey: true })
  fireEvent.keyUp(canvas, { key: 'Shift', code: 'ShiftLeft' })
  await pass(50)
  expect([...new Set(moves.slice(grabbing).map(move => move.keys.join('+')))]).toEqual(['shift', 'shift+up'])
  expect(isUp()).toBe(true)
  expect(view.getByRole('button', { name: 'Shift' })).toBeTruthy()

  stream.push('machine_frame', { ...frame(dos, green, 2), watches_keys: false })
  await pass(50)
  const sent = moves.length
  expect(view.queryByRole('button', { name: 'Shift' })).toBeNull()
  fireEvent.keyDown(canvas, { key: 'Shift', code: 'ShiftLeft', shiftKey: true })
  fireEvent.keyUp(canvas, { key: 'Shift', code: 'ShiftLeft' })
  fireEvent.keyDown(canvas, { key: 'y', code: 'KeyY' })
  await pass(500)
  fireEvent.keyUp(canvas, { key: 'y', code: 'KeyY' })
  await pass(50)
  expect(moves.slice(sent)).toEqual([{ keys: ['y'] }])
})

it('holds an MSX key button while the pointer is down, and taps it once from the keyboard', async () => {
  const { view, moves, pass, held, isUp } = await liveMsx()
  const button = view.getByRole('button', { name: '→' })
  fireEvent.pointerDown(button, { button: 0 })
  await pass(500)
  fireEvent.pointerUp(button, { button: 0 })
  fireEvent.click(button, { detail: 1 })
  await pass(50)
  expect(isUp()).toBe(true)
  expect(held()).toBeGreaterThanOrEqual(27)
  expect(held()).toBeLessThanOrEqual(33)

  const sent = moves.length
  fireEvent.click(button)
  await pass(1_000)
  expect(moves.slice(sent)).toEqual([{ keys: ['right'], hold_frames: 5, frames: 15 }])
})

it.each(['keyboard', 'button'])('sends the short overlap of an MSX %s key and a button as a chord', async hand => {
  const { view, canvas, answers, pass, moves, isUp } = await liveMsx()
  const enter = view.getByRole('button', { name: 'Enter' })
  const space = view.getByRole('button', { name: 'Space' })
  answers.hold()
  if (hand === 'keyboard') fireEvent.keyDown(canvas, { key: 'Enter', code: 'Enter' })
  else fireEvent.pointerDown(enter, { button: 0 })
  await pass(100)
  fireEvent.pointerDown(space, { button: 0 })
  await pass(20)
  if (hand === 'keyboard') fireEvent.keyUp(canvas, { key: 'Enter', code: 'Enter' })
  else fireEvent.pointerUp(enter, { button: 0 })
  await pass(80)
  fireEvent.pointerUp(space, { button: 0 })
  answers.release()
  await pass(500)
  expect(moves.filter(move => move.keys.length === 2)).toEqual([
    { keys: ['return', 'space'], hold_frames: 5, frames: 5 },
  ])
  expect(moves.at(-1)?.keys).toEqual(['space'])
  expect(isUp()).toBe(true)
})

const keyUpUnseen: ReadonlyArray<readonly [when: string, happen: (canvas: HTMLElement) => void]> = [
  ['the window loses the keyboard', () => { fireEvent.blur(window) }],
  ['the focus leaves the screen', (canvas) => { fireEvent.blur(canvas) }],
  ['Command goes down', (canvas) => { fireEvent.keyDown(canvas, { key: 'Meta', code: 'MetaLeft', metaKey: true }) }],
]

it('does not say an MSX key is still held after it was taken back', async () => {
  const { view, canvas, pass, answers } = await liveMsx()
  answers.hold()
  fireEvent.keyDown(canvas, { key: 'ArrowRight', code: 'ArrowRight' })
  await pass(100)
  fireEvent.keyDown(canvas, { key: ' ', code: 'Space' })
  fireEvent.click(view.getByRole('button', { name: '기다리는 입력 지우기' }))
  answers.release()
  await pass(50)
  expect(view.container.textContent).toContain('right 전달됨')
  expect(view.container.textContent).not.toContain('누르는 중')
})

it.each(keyUpUnseen)('lets an MSX key go when %s', async (_, happen) => {
  const { canvas, moves, pass, isUp } = await liveMsx()
  fireEvent.keyDown(canvas, { key: 'ArrowRight', code: 'ArrowRight' })
  await pass(200)
  expect(isUp()).toBe(false)
  happen(canvas)
  await pass(50)
  expect(isUp()).toBe(true)
  const sent = moves.length
  await pass(1_000)
  expect(moves).toHaveLength(sent)
})

it('does not hold an MSX key on into the machine that replaced the one it was for', async () => {
  const { view, canvas, stream, moves, pass } = await liveMsx()
  fireEvent.keyDown(canvas, { key: 'ArrowRight', code: 'ArrowRight' })
  await pass(200)
  stream.push('machine_frame', { ...frame(machineStreamSources[1], green, 1), incarnation: 'worker-2' })
  await pass(50)
  const sent = moves.length
  await pass(1_000)
  expect(moves).toHaveLength(sent)
  expect(view.container.textContent).toContain('이전 입력을 멈췄습니다')
})

// A DOS press that succeeded with this many of its keys in the machine.
const dosTook = (keys_pressed: number, hold_id?: string) =>
  Response.json({ ok: true, message: '', data: { keys_pressed, hold_id, unsaved: [] } })
const releasedController = () => Response.json({ ok: true, data: { controller: null } })

async function liveDos(answers: Array<Response | Promise<Response>>) {
  const machine = machineStreamSources[0]
  const stream = machineStream()
  setObserverSseInstanceId(fixtureInstance)
  stream.push('machine_frame', frame(machine, red, 1))
  const fetchMock = vi.fn<typeof fetch>().mockResolvedValueOnce(stream.response)
  for (const answer of answers) fetchMock.mockReturnValueOnce(Promise.resolve(answer))
  stubFetch(fetchMock)
  const drawImage = capturePixels()
  const view = render(html`<${MachineSpectator} source=${machine} epoch=${currentSessionEpoch()} />`)
  await waitFor(() => expect(drawImage).toHaveBeenCalledTimes(1))
  const canvas = view.getByLabelText(machine.label + ' 실시간 화면')
  const pressed = () => fetchMock.mock.calls.slice(1).map(call => JSON.parse(String(call[1]?.body)).keys)
  return { view, canvas, fetchMock, pressed, stream, drawImage }
}

it.each(['no_machine', 'unavailable', 'replacement', 'ordinary'])('keeps waiting keys only for a continuous screen after %s', async (change) => {
  let answer!: (response: Response) => void
  const machine = machineStreamSources[0]
  const { view, canvas, pressed, stream, drawImage } = await liveDos([
    new Promise<Response>((resolve) => { answer = resolve }),
    dosTook(1),
  ])
  fireEvent.keyDown(canvas, { key: '1' })
  fireEvent.keyDown(canvas, { key: 'Enter' })
  if (change === 'no_machine') stream.push('machine_frame', { source_kind: machine.captureKind, state: 'no_machine' })
  if (change === 'unavailable') stream.push('unavailable', {})
  const next = frame(machine, green, 2)
  if (change === 'replacement') next.incarnation = 'worker-2'
  stream.push('machine_frame', next)
  await waitFor(() => expect(drawImage).toHaveBeenCalledTimes(2))
  await act(async () => { answer(dosTook(1)) })
  if (change === 'ordinary') expect(pressed()).toEqual([['1'], ['return']])
  else {
    expect(pressed()).toEqual([['1']])
    expect(view.container.textContent).toContain('보내지 않음: return')
  }
})

it('does not let a late refusal drop a key for the replacement machine', async () => {
  let answer!: (response: Response) => void
  const { view, canvas, pressed, stream, drawImage } = await liveDos([
    new Promise<Response>((resolve) => { answer = resolve }),
    dosTook(1),
  ])
  fireEvent.keyDown(canvas, { key: '1' })
  fireEvent.keyDown(canvas, { key: 'Enter' })
  stream.push('machine_frame', { ...frame(machineStreamSources[0], green, 1), incarnation: 'worker-2' })
  await waitFor(() => expect(drawImage).toHaveBeenCalledTimes(2))
  fireEvent.click(view.getByRole('button', { name: '2' }))
  expect(pressed()).toEqual([['1']])
  await act(async () => { answer(Response.json({ ok: false }, { status: 400 })) })
  expect(pressed()).toEqual([['1'], ['2']])
  expect(view.container.textContent).toContain('2 전달됨')
})

it('sends the keys made while an input is pending after it in one call, in order, without locking a button', async () => {
  let answer!: (response: Response) => void
  const { view, canvas, pressed } = await liveDos([
    new Promise<Response>((resolve) => { answer = resolve }),
    dosTook(2),
  ])

  fireEvent.keyDown(canvas, { key: '1' })
  fireEvent.click(view.getByRole('button', { name: 'Enter' }))
  fireEvent.keyDown(canvas, { key: 'y' })
  expect(pressed()).toEqual([['1']])
  expect((view.getByRole('button', { name: 'Enter' }) as HTMLButtonElement).disabled).toBe(false)
  await waitFor(() => expect(view.container.textContent).toContain('1 보내는 중… · 다음 차례: return y'))
  expect(pressed()).toEqual([['1']])

  answer(dosTook(1))
  await waitFor(() => expect(view.container.textContent).toContain('return y 전달됨'))
  expect(pressed()).toEqual([['1'], ['return', 'y']])
  expect(view.container.textContent).not.toContain('다음 차례')
})

it('sends the rest of the keys first when the DOS call stopped between two of them', async () => {
  let first!: (response: Response) => void
  let second!: (response: Response) => void
  const { view, canvas, pressed } = await liveDos([
    new Promise<Response>((resolve) => { first = resolve }),
    new Promise<Response>((resolve) => { second = resolve }),
    dosTook(2),
    dosTook(1),
  ])
  for (const key of ['1', '2', '3', '4']) fireEvent.keyDown(canvas, { key })
  first(dosTook(1))
  await waitFor(() => expect(pressed()).toEqual([['1'], ['2', '3', '4']]))
  fireEvent.keyDown(canvas, { key: 'Enter' })
  second(dosTook(1))
  await waitFor(() => expect(view.container.textContent).toContain('return 전달됨'))
  expect(pressed()).toEqual([['1'], ['2', '3', '4'], ['3', '4'], ['return']])
})

it.each([
  ['no result', {}],
  ['no count', { ok: true }],
  ['a refusal over HTTP 200', { ok: false, data: { keys_pressed: 1, unsaved: [] } }],
  ['an impossible count', { ok: true, data: { keys_pressed: 2, unsaved: [] } }],
] as const)('does not confirm or repeat a single DOS key on %s', async (_, reply) => {
  let answer!: (response: Response) => void
  const { view, canvas, pressed } = await liveDos([
    new Promise<Response>((resolve) => { answer = resolve }),
  ])
  fireEvent.keyDown(canvas, { key: '1' })
  fireEvent.keyDown(canvas, { key: '2' })
  answer(Response.json(reply))
  await waitFor(() => expect(view.container.textContent).toContain('보내지 않음: 2'))
  expect(view.container.textContent).not.toContain('1 전달됨')
  expect(pressed()).toEqual([['1']])
})

it.each([
  [202, { ok: true, data: { keys_pressed: 1, unsaved: [] } }],
  [200, { ok: true, effect_disposition: 'proven_pre_effect', data: { keys_pressed: 1, unsaved: [] } }],
  [400, { ok: false, effect_disposition: 'effect_outcome_unknown' }],
  [400, { ok: false, message: 'sangsu holds the controller' }],
  [503, { ok: false }],
] as const)('stops after an ambiguous DOS result over HTTP %i', async (status, reply) => {
  let resolve!: (response: Response) => void
  const { view, canvas, pressed } = await liveDos([new Promise<Response>(done => { resolve = done })])
  fireEvent.keyDown(canvas, { key: '1' })
  fireEvent.keyDown(canvas, { key: '2' })
  resolve(Response.json(reply, { status }))
  await waitFor(() => expect(view.container.textContent).toContain('보내지 않음: 2'))
  expect(view.container.textContent).not.toContain('1 전달됨')
  expect(view.container.textContent).not.toContain('1 실패')
  expect(pressed()).toEqual([['1']])
})

it('distinguishes the delivered DOS prefix from a failed write and still releases the controller', async () => {
  let first!: (response: Response) => void
  const { view, canvas, fetchMock } = await liveDos([
    new Promise<Response>((resolve) => { first = resolve }),
    Response.json({ ok: true, data: { keys_pressed: 1, unsaved: ['ledger write'], autosave: { saved: true } } }),
    releasedController(),
  ])
  for (const key of ['1', '2', '3']) fireEvent.keyDown(canvas, { key })
  fireEvent.click(view.getByText('컨트롤러 놓기'))
  first(dosTook(1))
  await waitFor(() => expect(view.container.textContent).toContain('컨트롤러 놓기 전달됨'))
  expect(view.container.textContent).toContain('2 전달됨 · 저장 실패 · 보내지 않음: 3')
  expect(routes(fetchMock)).toEqual([
    ['press', '{"keys":["1"]}'], ['press', '{"keys":["2","3"]}'], ['pass', '{}'],
  ])
})

it.each([
  [200, { ok: false }],
  [200, { ok: true }],
  [202, { ok: true, data: { controller: null } }],
  [200, { ok: true, data: { controller: 'other' } }],
  [200, { ok: true, data: { controller: null }, error: 'busy' }],
] as const)('requires a final controller release answer (%i, %j)', async (status, reply) => {
  const { view, fetchMock } = await liveDos([Response.json(reply, { status })])
  fireEvent.click(view.getByText('컨트롤러 놓기'))
  await waitFor(() => expect(view.container.textContent).toContain('컨트롤러 놓기 결과를 확인하지 못했습니다'))
  expect(view.container.textContent).not.toContain('컨트롤러 놓기 전달됨')
  expect(routes(fetchMock)).toEqual([['pass', '{}']])
})

it('sends no key again when the DOS answer does not say how many went in', async () => {
  let answer!: (response: Response) => void
  const { view, canvas, pressed } = await liveDos([
    new Promise<Response>((resolve) => { answer = resolve }),
    Response.json({ ok: true }),
  ])
  for (const key of ['1', '2', '3']) fireEvent.keyDown(canvas, { key })
  answer(dosTook(1))
  await waitFor(() => expect(view.container.textContent).toContain('몇 개가 들어갔는지 확인하지 못했습니다'))
  expect(pressed()).toEqual([['1'], ['2', '3']])
})

it('lets the DOS controller go after the keys made before it', async () => {
  let answer!: (response: Response) => void
  const { view, canvas, fetchMock } = await liveDos([
    new Promise<Response>((resolve) => { answer = resolve }),
    dosTook(2),
    releasedController(),
  ])
  for (const key of ['1', '0', 'Enter']) fireEvent.keyDown(canvas, { key })
  fireEvent.click(view.getByText('컨트롤러 놓기'))
  answer(dosTook(1))
  await waitFor(() => expect(view.container.textContent).toContain('컨트롤러 놓기 전달됨'))
  expect(routes(fetchMock)).toEqual([
    ['press', '{"keys":["1"]}'], ['press', '{"keys":["0","return"]}'], ['pass', '{}'],
  ])
})

const routes = (fetchMock: { mock: { calls: Parameters<typeof fetch>[] } }) =>
  fetchMock.mock.calls.slice(1).map(call => [String(call[0]).split('/').at(-1), call[1]?.body])

const failedKeys: ReadonlyArray<readonly [what: string, answer: () => Response | Promise<Response>]> = [
  ['is refused', () => Response.json({ ok: false, message: '다른 사람이 조작 중입니다' }, { status: 400 })],
  ['gets no answer', () => Promise.reject(new TypeError('network'))],
  ['does not say how many went in', () => Response.json({ ok: true })],
]

it.each(failedKeys)('still lets the DOS controller go when a key before it %s', async (_, failing) => {
  let first!: (response: Response) => void
  let second!: (response: Response | Promise<Response>) => void
  const { view, canvas, fetchMock } = await liveDos([
    new Promise<Response>((resolve) => { first = resolve }),
    new Promise<Response>((resolve) => { second = resolve }),
    releasedController(),
  ])
  for (const key of ['1', '0', 'Enter']) fireEvent.keyDown(canvas, { key })
  first(dosTook(1))
  await waitFor(() => expect(fetchMock).toHaveBeenCalledTimes(3))
  fireEvent.keyDown(canvas, { key: 'y' })
  fireEvent.click(view.getByText('컨트롤러 놓기'))
  second(failing())
  await waitFor(() => expect(view.container.textContent).toContain('컨트롤러 놓기 전달됨'))
  expect(view.container.textContent).toContain('보내지 않음: y')
  expect(routes(fetchMock)).toEqual([
    ['press', '{"keys":["1"]}'], ['press', '{"keys":["0","return"]}'], ['pass', '{}'],
  ])
})

it('does not send the rest of a DOS call once the waiting keys were taken back', async () => {
  let first!: (response: Response) => void
  let second!: (response: Response) => void
  const { view, canvas, pressed } = await liveDos([
    new Promise<Response>((resolve) => { first = resolve }),
    new Promise<Response>((resolve) => { second = resolve }),
    dosTook(1),
  ])
  for (const key of ['1', '2', '3', '4']) fireEvent.keyDown(canvas, { key })
  first(dosTook(1))
  await waitFor(() => expect(pressed()).toEqual([['1'], ['2', '3', '4']]))
  fireEvent.keyDown(canvas, { key: 'Enter' })
  fireEvent.click(await view.findByRole('button', { name: '기다리는 입력 지우기' }))
  second(dosTook(1))
  await waitFor(() => expect(view.container.textContent).toContain('2 전달됨 · 보내지 않음: 3 4'))
  fireEvent.keyDown(canvas, { key: '5' })
  await waitFor(() => expect(view.container.textContent).toContain('5 전달됨'))
  expect(pressed()).toEqual([['1'], ['2', '3', '4'], ['5']])
})

it('says both when a DOS key and letting the controller go after it fail', async () => {
  let answer!: (response: Response) => void
  const refused = (message: string) => Response.json({ ok: false, effect_disposition: 'proven_pre_effect', message }, { status: 400 })
  const { view, canvas, fetchMock } = await liveDos([
    new Promise<Response>((resolve) => { answer = resolve }),
    refused('둘째 거절'),
  ])
  fireEvent.keyDown(canvas, { key: '1' })
  fireEvent.click(view.getByText('컨트롤러 놓기'))
  answer(refused('첫째 거절'))
  await waitFor(() => expect(view.container.textContent).toContain('컨트롤러 놓기 실패'))
  expect(view.container.textContent).toContain('1 실패')
  expect(routes(fetchMock)).toEqual([['press', '{"keys":["1"]}'], ['pass', '{}']])
})

it('takes no DOS key while the controller is being let go, and takes the next one after', async () => {
  let answer!: (response: Response) => void
  const { view, canvas, fetchMock } = await liveDos([
    new Promise<Response>((resolve) => { answer = resolve }),
    dosTook(1),
  ])
  fireEvent.click(view.getByText('컨트롤러 놓기'))
  fireEvent.keyDown(canvas, { key: '1' })
  expect(view.container.textContent).toContain('보내지 않음: 1')
  fireEvent.click(view.getByRole('button', { name: '2' }))
  expect(view.container.textContent).toContain('보내지 않음: 2')
  fireEvent.click(view.getByText('컨트롤러 놓기'))
  answer(releasedController())
  await waitFor(() => expect(view.container.textContent).toContain('컨트롤러 놓기 전달됨'))
  expect(routes(fetchMock)).toEqual([['pass', '{}']])
  fireEvent.keyDown(canvas, { key: '3' })
  await waitFor(() => expect(view.container.textContent).toContain('3 전달됨'))
  expect(routes(fetchMock)).toEqual([['pass', '{}'], ['press', '{"keys":["3"]}']])
})

it('sends a DOS key button once for a pointer, when it goes down', async () => {
  const { view, pressed } = await liveDos([dosTook(1), dosTook(1)])
  const button = view.getByRole('button', { name: '→' })
  fireEvent.pointerDown(button, { button: 0 })
  expect(pressed()).toEqual([['right']])
  fireEvent.pointerUp(button, { button: 0 })
  fireEvent.click(button, { detail: 1 })
  await waitFor(() => expect(view.container.textContent).toContain('right 전달됨'))
  expect(pressed()).toEqual([['right']])
})

it('does not send the keys behind one the machine refused, and names them', async () => {
  const refused = new Response(JSON.stringify({ ok: false, effect_disposition: 'proven_pre_effect', message: 'sangsu holds the controller' }), {
    status: 400, headers: { 'Content-Type': 'application/json' },
  })
  let answer!: (response: Response) => void
  const { view, canvas, pressed } = await liveDos([
    new Promise<Response>((resolve) => { answer = resolve }),
    dosTook(1),
  ])

  fireEvent.keyDown(canvas, { key: '1' })
  fireEvent.keyDown(canvas, { key: 'Enter' })
  answer(refused)
  await waitFor(() => expect(view.container.textContent).toContain('1 실패: '))
  expect(view.container.textContent).toContain('보내지 않음: return')
  expect(pressed()).toEqual([['1']])

  fireEvent.click(view.getByRole('button', { name: '2' }))
  await waitFor(() => expect(view.container.textContent).toContain('2 전달됨'))
  expect(pressed()).toEqual([['1'], ['2']])
})

it('takes back the keys still waiting when asked, and sends the next one made', async () => {
  let answer!: (response: Response) => void
  const { view, canvas, pressed } = await liveDos([
    new Promise<Response>((resolve) => { answer = resolve }),
    dosTook(1),
  ])

  fireEvent.keyDown(canvas, { key: 'Enter' })
  fireEvent.keyDown(canvas, { key: 'Enter' })
  fireEvent.keyDown(canvas, { key: 'y' })
  fireEvent.click(await view.findByRole('button', { name: '기다리는 입력 지우기' }))
  expect(view.container.textContent).toContain('return 보내는 중… · 보내지 않음: return y')
  expect(view.queryByRole('button', { name: '기다리는 입력 지우기' })).toBeNull()

  answer(dosTook(1))
  await waitFor(() => expect(view.container.textContent).toContain('return 전달됨'))
  expect(pressed()).toEqual([['return']])
  fireEvent.click(view.getByRole('button', { name: '3' }))
  await waitFor(() => expect(view.container.textContent).toContain('3 전달됨'))
  expect(pressed()).toEqual([['return'], ['3']])
})

it.each(['clear', 'drain', 'other'])('returns focus only when the waiting button owned it on %s', async (mode) => {
  let answer!: (response: Response) => void
  const { view, canvas } = await liveDos([
    new Promise<Response>((resolve) => { answer = resolve }),
    dosTook(1),
  ])
  fireEvent.keyDown(canvas, { key: '1' })
  fireEvent.keyDown(canvas, { key: 'Enter' })
  const clear = await view.findByRole('button', { name: '기다리는 입력 지우기' })
  const other = view.getByRole('button', { name: '소리 켜기' })
  if (mode === 'other') other.focus()
  else clear.focus()
  if (mode === 'clear') fireEvent.click(clear)
  await act(async () => { answer(dosTook(1)) })
  expect(clear.isConnected).toBe(false)
  expect(document.activeElement).toBe(mode === 'other' ? other : canvas)
})

it('offers the digit and y/n keys a menu prompt asks for', async () => {
  const { view, pressed } = await liveDos([dosTook(1), dosTook(1)])
  const choices = within(view.getByRole('group', { name: 'DOS 숫자·선택 키' }))
  expect(choices.getAllByRole('button').map(button => button.textContent))
    .toEqual(['1', '2', '3', '4', '5', '6', '7', '8', '9', '0', 'y', 'n'])
  fireEvent.click(choices.getByRole('button', { name: '4' }))
  await waitFor(() => expect(view.container.textContent).toContain('4 전달됨'))
  fireEvent.click(choices.getByRole('button', { name: 'n' }))
  await waitFor(() => expect(view.container.textContent).toContain('n 전달됨'))
  expect(pressed()).toEqual([['4'], ['n']])
})

it('leaves browser shortcuts and unknown keys alone', () => {
  const plain = { ctrlKey: false, metaKey: false, altKey: false, shiftKey: false, code: '' }
  expect(machineKey({ ...plain, key: 'y' })).toBe('y')
  expect(machineKey({ ...plain, key: ' ' })).toBe('space')
  expect(machineKey({ ...plain, key: 'Tab' })).toBeNull()
  expect(machineKey({ ...plain, key: 'r', metaKey: true })).toBeNull()
  expect(machineKey({ ...plain, key: 'Alt', altKey: true })).toBeNull()
  const { modifiers } = newKeyboard('msx')
  expect(machineKey({ ...plain, key: 'Alt', altKey: true }, modifiers)).toBe('graph')
  expect(machineKey({ ...plain, key: 'å', code: 'KeyA', altKey: true }, modifiers)).toBe('a')
  expect(machineKey({ ...plain, key: 'ArrowLeft', code: 'ArrowLeft', ctrlKey: true }, modifiers)).toBe('left')
})

it('names a key an input method composed by where it sits on a US keyboard', () => {
  const plain = { ctrlKey: false, metaKey: false, altKey: false, shiftKey: false }
  expect(machineKey({ ...plain, key: 'ㅛ', code: 'KeyY' })).toBe('y')
  expect(machineKey({ ...plain, key: 'ㅜ', code: 'KeyN' })).toBe('n')
  expect(machineKey({ ...plain, key: 'Process', code: 'Digit3' })).toBe('3')
  expect(machineKey({ ...plain, key: 'ㅃ', code: 'KeyQ', shiftKey: true })).toBe('Q')
  expect(machineKey({ ...plain, key: 'Process', code: 'Digit1', shiftKey: true })).toBeNull()
  expect(machineKey({ ...plain, key: 'ㅛ', code: 'KeyY', ctrlKey: true })).toBeNull()
  expect(machineKey({ ...plain, key: 'Process', code: 'NumpadEnter' })).toBeNull()
  expect(machineKey({ ...plain, key: 'Process', code: 'Enter' })).toBe('return')
  expect(machineKey({ ...plain, key: 'Process', code: 'Space' })).toBe('space')
  expect(machineKey({ ...plain, key: 'Process', code: 'ArrowUp' })).toBe('up')
  // A layout's own character or a dead key stands for no US key.
  expect(machineKey({ ...plain, key: 'é', code: 'Digit2' })).toBeNull()
  expect(machineKey({ ...plain, key: 'Dead', code: 'Digit6' })).toBeNull()
  expect(machineKey({ ...plain, key: 'ą', code: 'KeyA' })).toBeNull()
})

it('names the DOS controller holder and lists the newest actions under the screen', async () => {
  const dos = machineStreamSources[0]
  const stream = machineStream()
  setObserverSseInstanceId(fixtureInstance)
  const seat = vi.fn(() => json(seatOf('goo-yang-bong')))
  stubFetch(vi.fn<typeof fetch>().mockResolvedValue(stream.response), undefined, seat)
  const drawImage = capturePixels()
  const view = render(html`<${MachineSpectator} source=${dos} epoch=${currentSessionEpoch()} />`)
  const at = (second: number) => new Date(2026, 11, 11, 14, 0, second).getTime() / 1000
  const activity = Array.from({ length: 7 }, (_, index) => ({
    at: at(10 - index), who: index === 0 ? 'goo-yang-bong' : 'worker start', action: 'press ' + index,
  }))
  stream.push('machine_frame', { ...frame(dos, red, 1), activity })
  await waitFor(() => expect(view.getByText('goo-yang-bong 님 차례입니다')).toBeTruthy())
  const rows = within(view.getByRole('region', { name: 'DOS 최근 기록' })).getAllByRole('listitem')
    .map(row => row.textContent?.replace(/\s+/g, ' ').trim())
  expect(rows).toEqual([
    '14:00:10 goo-yang-bong · press 0', '14:00:09 worker start · press 1', '14:00:08 worker start · press 2',
    '14:00:07 worker start · press 3', '14:00:06 worker start · press 4',
  ])

  stream.push('machine_frame', { ...frame(dos, green, 2), activity })
  await waitFor(() => expect(drawImage).toHaveBeenCalledTimes(2))
  await waitFor(() => expect(seat).toHaveBeenCalledTimes(2))
})

it('reads no controller for MSX and lists nothing when its frames carry no feed', async () => {
  const msx = machineStreamSources[1]
  const stream = machineStream()
  setObserverSseInstanceId(fixtureInstance)
  const seat = vi.fn(() => json(seatOf(null)))
  stubFetch(vi.fn<typeof fetch>().mockResolvedValue(stream.response), undefined, seat)
  const drawImage = capturePixels()
  const view = render(html`<${MachineSpectator} source=${msx} epoch=${currentSessionEpoch()} />`)
  stream.push('machine_frame', frame(msx, red, 1))
  await waitFor(() => expect(drawImage).toHaveBeenCalledTimes(1))
  expect(seat).not.toHaveBeenCalled()
  expect(view.queryByRole('region', { name: 'MSX 최근 기록' })).toBeNull()
})

it('still draws a frame whose feed it cannot read, and says so', async () => {
  const dos = machineStreamSources[0]
  const stream = machineStream()
  setObserverSseInstanceId(fixtureInstance)
  stubFetch(vi.fn<typeof fetch>().mockResolvedValue(stream.response), undefined, () => new Response('', { status: 500 }))
  capturePixels()
  const view = render(html`<${MachineSpectator} source=${dos} epoch=${currentSessionEpoch()} />`)
  const canvas = view.getByLabelText(dos.label + ' 실시간 화면') as HTMLCanvasElement
  stream.push('machine_frame', { ...frame(dos, red, 1), activity: 'press up' })
  await waitFor(() => expect(view.getByText('최근 기록을 읽지 못했습니다.')).toBeTruthy())
  expect(canvas.hidden).toBe(false)
  await waitFor(() => expect(view.getByText('조종권을 확인하지 못했습니다.')).toBeTruthy())
})

it.each([
  { panel: 700, frameWidth: 320, width: '640px' },
  { panel: 600, frameWidth: 640, width: '100%' },
])('draws a $frameWidth px frame $width wide in a $panel px panel', async ({ panel, frameWidth, width }) => {
  vi.stubGlobal('ResizeObserver', class {
    constructor(private readonly report: ResizeObserverCallback) {}
    observe() { this.report([{ contentRect: { width: panel } } as ResizeObserverEntry], this as unknown as ResizeObserver) }
    disconnect() {}
  })
  const msx = machineStreamSources[1]
  const stream = machineStream()
  setObserverSseInstanceId(fixtureInstance)
  stubFetch(vi.fn<typeof fetch>().mockResolvedValue(stream.response))
  const drawImage = capturePixels()
  vi.stubGlobal('createImageBitmap', async () => ({ width: frameWidth, height: 200, close() {} }))
  const view = render(html`<${MachineSpectator} source=${msx} epoch=${currentSessionEpoch()} />`)
  const canvas = view.getByLabelText(msx.label + ' 실시간 화면') as HTMLCanvasElement
  stream.push('machine_frame', frame(msx, red, 1))
  await waitFor(() => expect(drawImage).toHaveBeenCalledTimes(1))
  await waitFor(() => expect(canvas.style.width).toBe(width))
})

it('reads the DOS holder again when the controller changes hands without a new screen', async () => {
  const dos = machineStreamSources[0]
  const stream = machineStream()
  setObserverSseInstanceId(fixtureInstance)
  const holders = ['goo-yang-bong', 'operator']
  const seat = vi.fn(() => json(seatOf(holders.shift() ?? 'operator')))
  stubFetch(vi.fn<typeof fetch>().mockResolvedValue(stream.response), undefined, seat)
  capturePixels()
  const view = render(html`<${MachineSpectator} source=${dos} epoch=${currentSessionEpoch()} />`)
  stream.push('machine_frame', frame(dos, red, 1))
  await waitFor(() => expect(view.getByText('goo-yang-bong 님 차례입니다')).toBeTruthy())

  const pass = { type: 'workspace_dataset_changed', dataset: 'machine_live', machine: 'dos', ts_unix: 2 }
  act(() => { for (const listener of observerFrames) listener({ data: pass }) })
  await waitFor(() => expect(view.getByText('내 차례입니다 (operator)')).toBeTruthy())
  expect(seat).toHaveBeenCalledTimes(2)
})

// Web Audio as far as the viewer uses it. Each context starts suspended, as a
// browser makes one outside a gesture, and runs once resumed.
function stubAudio() {
  const made: FakeAudioContext[] = []
  class FakeAudioContext {
    state: AudioContextState = 'suspended'
    onstatechange: (() => void) | null = null
    destination = {}
    resume = vi.fn(async () => { this.state = 'running'; this.onstatechange?.() })
    close = vi.fn(async () => { this.state = 'closed' })
    createBuffer = vi.fn((channels: number, length: number, rate: number) => {
      const data = new Float32Array(length)
      return { numberOfChannels: channels, length, sampleRate: rate, getChannelData: () => data }
    })
    played: { buffer: unknown; started: number; stopped: number }[] = []
    createBufferSource = vi.fn(() => {
      const node = { buffer: null as unknown, started: 0, stopped: 0, onended: null,
        connect: vi.fn(), start() { node.started += 1 }, stop() { node.stopped += 1 } }
      this.played.push(node)
      return node
    })
    constructor() { made.push(this) }
  }
  vi.stubGlobal('AudioContext', FakeAudioContext)
  return made
}

// A 1000 Hz square wave's first samples, as a mono 16-bit PCM WAV file.
function toneWav(samples: number): ArrayBuffer {
  const view = new DataView(new ArrayBuffer(44 + samples * 2))
  const tag = (at: number, text: string) => { for (let i = 0; i < 4; i += 1) view.setUint8(at + i, text.charCodeAt(i)) }
  tag(0, 'RIFF'); view.setUint32(4, 36 + samples * 2, true); tag(8, 'WAVE')
  tag(12, 'fmt '); view.setUint32(16, 16, true); view.setUint16(20, 1, true); view.setUint16(22, 1, true)
  view.setUint32(24, 49_716, true); view.setUint32(28, 49_716 * 2, true)
  view.setUint16(32, 2, true); view.setUint16(34, 16, true)
  tag(36, 'data'); view.setUint32(40, samples * 2, true)
  for (let i = 0; i < samples; i += 1) view.setInt16(44 + i * 2, Math.floor(i / 25) % 2 === 0 ? 8000 : -8000, true)
  return view.buffer
}

const soundPath = '/api/v1/lane-addons/live/sound.wav?'
const clipSound = (count: number) => ({
  kind: 'clip', origin: 0, first_sample: count * 100, samples: 100, rate: 49_716,
  wav: { uri: 'lane-wav:' + 'a'.repeat(64), sha256: 'a'.repeat(64) },
})

it('makes no AudioContext and reads no clip until its button is pressed, then plays the next move', async () => {
  const dos = machineStreamSources[0]
  const made = stubAudio()
  const stream = machineStream()
  setObserverSseInstanceId(fixtureInstance)
  const clips: string[] = []
  stubFetch(async (input) => {
    const url = String(input)
    if (url.includes(soundPath)) {
      clips.push(url)
      return new Response(toneWav(100), { headers: { 'Content-Type': 'audio/wav' } })
    }
    return url.includes('/press') ? dosTook(1) : stream.response
  })
  const drawImage = capturePixels()
  const view = render(html`<${MachineSpectator} source=${dos} epoch=${currentSessionEpoch()} />`)
  stream.push('machine_frame', { ...frame(dos, red, 1), sound: clipSound(1) })
  await waitFor(() => expect(drawImage).toHaveBeenCalledTimes(1))
  const canvas = view.getByLabelText(dos.label + ' 실시간 화면')
  // A click on the screen and a key are moves, not a request for sound.
  fireEvent.click(canvas)
  fireEvent.keyDown(canvas, { key: 'ArrowUp' })
  await waitFor(() => expect(view.container.textContent).toContain('up 전달됨'))
  const button = view.getByRole('button', { name: '소리 켜기' })
  expect(made).toHaveLength(0)
  expect(clips).toHaveLength(0)

  fireEvent.click(button)
  expect(made).toHaveLength(1)
  expect(made[0]?.resume).toHaveBeenCalledTimes(1)
  await waitFor(() => expect(button.textContent).toBe('소리 끄기'))
  expect(clips).toHaveLength(0)

  stream.push('machine_frame', { ...frame(dos, green, 2), sound: clipSound(2) })
  await waitFor(() => expect(made[0]?.played[0]?.started).toBe(1))
  expect(clips).toEqual([soundPath + 'source_kind=dos_capture&incarnation=worker-1&change_count=2'])
  expect(made[0]?.createBuffer).toHaveBeenCalledWith(1, 100, 49_716)
})
