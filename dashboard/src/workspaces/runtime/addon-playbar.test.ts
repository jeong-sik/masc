import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, currentSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { html } from '../../lib/html'
import { AddonPlaybar } from './addon-playbar'
import type { LaneAddonInstanceRow } from './types'

const instance: LaneAddonInstanceRow = {
  instance_id: 'selected', incarnation: 'selected', addon_id: 'listening-room', title: 'Listening room',
  revision: 'installed', run_id: 'room', phase: { kind: 'attached' }, runtime_presence: 'live', stopping: false,
  action_schema: null, observation_seq: 1, rows_count: 0,
  package: { ui_category: 'voice_media', outputs: { playback: { lanes: ['program'] } } },
}
const commands = ['media_playbar', 'media_control', 'media_open', 'media_message']
const snapshot = {
  protocol: 'media_playbar_v1', active: true, phase: 'playing', request_id: 'episode',
  title: '저녁 라디오', played: 2, skipped: 1, segments_total: 5, segment_index: 3,
  current: { kind: 'music', title: 'Moonlight', artist: 'Quartet', provider: 'file' },
  next: { kind: 'speech', title: 'DJ' }, pending_control: null, mail: null,
}

interface Call { tool: string; arguments: Record<string, unknown> }

function stub(handler: (call: Call) => Promise<unknown> | unknown, tools = commands, effects = true, passive = true) {
  const calls: Call[] = []
  const headers: Record<string, unknown>[] = []
  const fetch = vi.fn(async (url: string, options: RequestInit) => {
    if (url !== '/api/v1/lane-addons/operator') throw new Error('Unexpected route')
    const body = JSON.parse(String(options.body))
    headers.push({ instance: body.instance_id, incarnation: body.expected_incarnation,
      csrf: new Headers(options.headers).get('x-masc-csrf-token'), credentials: options.credentials })
    if (body.mode === 'describe') return Response.json({
      schema: { properties: { tool: { type: 'string', enum: tools } } },
      operator_observation_effects: effects,
    })
    calls.push(body.arguments)
    return Response.json({ status: 'confirmed', result: await handler(body.arguments),
      ...(passive && body.arguments.tool === 'media_playbar' ? { 'io.github.jeong-sik/masc.observation-effect': 'reads_only' } : {}) })
  })
  vi.stubGlobal('fetch', fetch)
  return { calls, headers, fetch }
}

function mount(selected = instance) {
  return render(html`<${AddonPlaybar} instance=${selected} epoch=${currentSessionEpoch()} />`)
}

async function openPlayer() {
  const screen = mount()
  fireEvent.click(await screen.findByRole('button', { name: '플레이어 열기' }))
  return screen
}

it.each([[false, true], [true, false]])('avoids automatic reads for host=%s and worker=%s', async (host, worker) => {
  const { calls } = stub(() => snapshot, commands, host, worker)
  const screen = mount()
  const refresh = await screen.findByRole('button', { name: '플레이어 열기' })
  await act(async () => { document.dispatchEvent(new Event('visibilitychange')) })
  expect(calls).toHaveLength(0)
  fireEvent.click(refresh)
  await screen.findByText('Moonlight · Quartet')
  await act(async () => { document.dispatchEvent(new Event('visibilitychange')) })
  await act(async () => { fireEvent.click(screen.getByRole('button', { name: '방송 중지' })) })
  expect(calls.map(call => call.tool)).toEqual(['media_playbar', 'media_control'])
  expect(screen.queryByRole('button', { name: '청취 링크 받기' })).toBeNull()
  expect(screen.getByRole('button', { name: '곡 건너뛰기' }).hasAttribute('disabled')).toBe(true)
})

beforeEach(() => { authSession.value = makeSignedInSession({ role: 'admin' }) })
afterEach(() => { cleanup(); resetAuthStateForTests(); vi.unstubAllGlobals() })

it('only operates the selected installation for the local operator and its advertised commands', async () => {
  const { fetch, calls, headers } = stub(() => snapshot, ['existing_operation'])
  mount({ ...instance, runtime_presence: 'retained' })
  mount({ ...instance, package: { ui_category: 'analysis', outputs: { playback: {} } } })
  authSession.value = makeSignedInSession({ role: 'worker' })
  mount()
  expect(fetch).not.toHaveBeenCalled()
  authSession.value = makeSignedInSession({ role: 'admin' })
  const screen = mount()
  await act(async () => {})
  expect(headers).toEqual([{ instance: 'selected', incarnation: 'selected', csrf: 'csrf-test-token', credentials: 'same-origin' }])
  expect(calls).toEqual([])
  expect(screen.queryByRole('region', { name: 'PlayBar' })).toBeNull()
})

it('sends skip for the observed song only, follows the next speaker and stops the same episode', async () => {
  let skipped = false
  const { calls } = stub(call => {
    if (call.tool === 'media_playbar') return skipped
      ? { ...snapshot, segment_index: 4, current: { kind: 'panel', title: 'Guest' }, skipped: 2, next: undefined }
      : snapshot
    skipped = true
    return { phase: 'playing' }
  })
  const screen = await openPlayer()
  await screen.findByText('Moonlight · Quartet')
  fireEvent.click(screen.getByRole('button', { name: '곡 건너뛰기' }))
  await screen.findByText('패널 · Guest')
  expect(screen.queryByRole('button', { name: '곡 건너뛰기' })).toBeNull()
  fireEvent.click(screen.getByRole('button', { name: '방송 중지' }))
  await waitFor(() => expect(calls.filter(call => call.tool === 'media_control')).toEqual([
    { tool: 'media_control', arguments: { request_id: 'episode', control: { command: 'skip', segment_index: 3 } } },
    { tool: 'media_control', arguments: { request_id: 'episode', control: { command: 'stop' } } },
  ]))
})

it('accepts stop while a private link is pending and discards that late reply', async () => {
  let resolveLink: ((value: unknown) => void) | undefined
  const { calls } = stub(call => call.tool === 'media_open'
    ? new Promise(resolve => { resolveLink = resolve }) : snapshot)
  const screen = await openPlayer()
  fireEvent.click(await screen.findByRole('button', { name: '청취 링크 받기' }))
  await waitFor(() => expect(resolveLink).toBeTypeOf('function'))
  fireEvent.click(screen.getByRole('button', { name: '방송 중지' }))
  await waitFor(() => expect(calls).toContainEqual(
    { tool: 'media_control', arguments: { request_id: 'episode', control: { command: 'stop' } } }))
  await act(async () => {
    resolveLink?.({ request_id: 'episode', listener_url: 'http://127.0.0.1:9000/#' + 'a'.repeat(43) })
  })
  expect(screen.queryByRole('link')).toBeNull()
})

it('rejects untrusted links and never applies a late private link after a workspace change', async () => {
  let later: ((value: unknown) => void) | undefined
  let omitLink = true
  stub(call => {
    if (call.tool === 'media_playbar') return snapshot
    if (omitLink) return { request_id: 'episode', listener_url: 'https://example.org/' }
    return new Promise(resolve => { later = resolve })
  })
  const screen = await openPlayer()
  const open = await screen.findByRole('button', { name: '청취 링크 받기' })
  fireEvent.click(open)
  await screen.findByRole('alert')
  expect(screen.queryByRole('link')).toBeNull()
  omitLink = false
  fireEvent.click(open)
  await waitFor(() => expect(later).toBeTypeOf('function'))
  await act(async () => {
    bumpSessionEpoch()
    later?.({ request_id: 'episode', listener_url: 'http://127.0.0.1:9000/#' + 'a'.repeat(43) })
  })
  expect(screen.queryByRole('link')).toBeNull()
})

it.each([401, 403])('ends the private player session on operator denial %d and describes again on retry', async status => {
  const { fetch, calls } = stub(() => snapshot)
  const screen = await openPlayer()
  const open = await screen.findByRole('button', { name: '청취 링크 받기' })
  fetch.mockResolvedValueOnce(Response.json({ error: 'permission denied' }, { status }))
  fireEvent.click(open)
  await screen.findByRole('alert')
  expect(screen.queryByText(snapshot.title)).toBeNull()
  expect(screen.queryByRole('button', { name: '방송 중지' })).toBeNull()
  await act(async () => { document.dispatchEvent(new Event('visibilitychange')) })
  expect(calls.map(call => call.tool)).toEqual(['media_playbar'])
  fireEvent.click(screen.getByRole('button', { name: '새로고침' }))
  await screen.findByRole('button', { name: '플레이어 열기' })
  expect(JSON.parse(String(fetch.mock.lastCall?.[1].body))).toMatchObject({ mode: 'describe' })
  expect(calls.map(call => call.tool)).toEqual(['media_playbar'])
})

it('keeps the selected stop action available after a temporary read failure', async () => {
  const { fetch, calls } = stub(() => snapshot, commands, false)
  const screen = await openPlayer()
  await screen.findByRole('button', { name: '방송 중지' })
  fetch.mockResolvedValueOnce(Response.json({ error: 'unavailable' }, { status: 503 }))
  fireEvent.click(screen.getByRole('button', { name: '새로고침' }))
  await screen.findByRole('alert')
  fireEvent.click(screen.getByRole('button', { name: '방송 중지' }))
  await waitFor(() => expect(calls.at(-1)).toEqual(
    { tool: 'media_control', arguments: { request_id: 'episode', control: { command: 'stop' } } }))
})

it('treats unknown playback states as unreadable and keeps stop available during a receipt outage', async () => {
  let down = false
  stub(() => down ? { protocol: snapshot.protocol, active: true, request_id: 'episode', phase: 'receipt_unavailable' }
    : { ...snapshot, phase: 'future-state' })
  const screen = await openPlayer()
  await screen.findByRole('alert')
  expect(screen.queryByRole('button', { name: '방송 중지' })).toBeNull()
  down = true
  fireEvent.click(screen.getByRole('button', { name: '새로고침' }))
  await screen.findByRole('button', { name: '방송 중지' })
  expect(screen.queryByRole('button', { name: '곡 건너뛰기' })).toBeNull()
})

const letter = {
  request_id: 'episode', message_id: 'original', kind: 'question', text: '첫 곡은요?',
  notification: 'retained', delivery: null, answer: null, state: 'pending',
}

it('keeps the private controls usable when mail is missing, invalid or belongs to a different show', async () => {
  let damaged = false
  stub(() => damaged ? { ...snapshot, mail_error: 'mail_unavailable' } : {
    ...snapshot, mail: { item: { ...letter, request_id: 'different' }, older: null, newer: null },
  })
  const screen = await openPlayer()
  await screen.findByRole('alert')
  expect(screen.queryByText(letter.text)).toBeNull()
  expect(screen.getByRole('button', { name: '질문 보내기' }).hasAttribute('disabled')).toBe(true)
  damaged = true
  await act(async () => { fireEvent.click(screen.getByRole('button', { name: '새로고침' })) })
  expect(screen.getByRole('button', { name: '방송 중지' }).hasAttribute('disabled')).toBe(false)
})

it('does not offer mail on compatible players without the optional message command', async () => {
  stub(() => snapshot, commands.filter(name => name !== 'media_message'))
  const screen = await openPlayer()
  await screen.findByRole('button', { name: '방송 중지' })
  expect(screen.queryByRole('textbox')).toBeNull()
  expect(screen.queryByRole('button', { name: '마이크' })).toBeNull()
})

it('uses the episode and stable message ID on retry and respects the UTF-8 budget', async () => {
  let accepted = false
  const { calls } = stub(call => {
    if (call.tool === 'media_playbar') return snapshot
    const message = call.arguments.message as Record<string, unknown>
    if (!accepted) {
      accepted = true
      return { ...letter, ...message, message_id: 'unrelated' }
    }
    return { ...letter, ...message, notification: 'manual' }
  }, commands, false)
  const screen = await openPlayer()
  const draft = await screen.findByRole('textbox', { name: 'DJ에게 보낼 사연' }) as HTMLTextAreaElement
  fireEvent.click(screen.getByRole('button', { name: '의견' }))
  const send = screen.getByRole('button', { name: '의견 보내기' })
  fireEvent.change(draft, { target: { value: '밤'.repeat(501) } })
  expect(send.hasAttribute('disabled')).toBe(true)
  const value = '밤'.repeat(500)
  fireEvent.change(draft, { target: { value } })
  expect(send.hasAttribute('disabled')).toBe(false)
  fireEvent.click(send)
  await screen.findByRole('alert')
  expect(draft.value).toBe(value)
  expect(calls.map(call => call.tool)).toEqual(['media_playbar', 'media_message'])
  fireEvent.click(send)
  await waitFor(() => expect(draft.value).toBe(''))
  const messages = calls.filter(call => call.tool === 'media_message')
  expect(messages[0]?.arguments).toEqual({
    request_id: 'episode', message: { message_id: expect.any(String), kind: 'opinion', text: value },
  })
  expect(messages[1]).toEqual(messages[0])
  expect(screen.getByText(/받은함 확인/)).toBeTruthy()
})

it('inspects a particular reply without losing a draft and resets both on an episode change', async () => {
  let next = false
  const { calls } = stub(call => {
    if (next) return { ...snapshot, request_id: 'next', title: '내일의 음악' }
    return call.arguments.message_id ? { ...snapshot, mail: {
      item: { ...letter, state: 'queued', delivery: 'on_air', answer: '이 곡은 재즈입니다.' },
      older: null, newer: 'last',
    } } : { ...snapshot, mail: { item: { ...letter, message_id: 'last', text: '의견입니다.' },
      older: 'original', newer: null } }
  })
  const screen = await openPlayer()
  const draft = await screen.findByRole('textbox') as HTMLTextAreaElement
  fireEvent.change(draft, { target: { value: '작성 중' } })
  fireEvent.click(screen.getByRole('button', { name: '이전 사연' }))
  await screen.findByText(/이 곡은 재즈/)
  expect(calls).toContainEqual({ tool: 'media_playbar', arguments: { request_id: 'episode', message_id: 'original' } })
  const refresh = screen.getByRole('button', { name: '새로고침' })
  await act(async () => { fireEvent.click(refresh) })
  expect(draft.value).toBe('작성 중')
  expect(screen.getByText(/낭독을 기다립니다/)).toBeTruthy()
  next = true
  fireEvent.click(refresh)
  await screen.findByText('내일의 음악')
  expect((screen.getByRole('textbox') as HTMLTextAreaElement).value).toBe('')
  expect(screen.queryByText(/이 곡은 재즈/)).toBeNull()
})

it('keeps the second confirmed message visible on manual hosts and can reopen the first', async () => {
  const messages: Record<string, unknown>[] = []
  stub(call => {
    if (call.tool === 'media_playbar') {
      if (!call.arguments.message_id) return snapshot
      const mail = call.arguments.message_id === messages[1]?.message_id
        ? { item: messages[1], older: messages[0]?.message_id, newer: null }
        : { item: messages[0], newer: messages[1]?.message_id, older: null }
      return { ...snapshot, mail }
    }
    const received = { ...letter, ...call.arguments.message as Record<string, unknown> }
    messages.push(received)
    return received
  }, commands, false)
  const screen = await openPlayer()
  const draft = await screen.findByRole('textbox')
  const send = screen.getByRole('button', { name: '질문 보내기' })
  for (const text of ['첫 사연', '두 번째 사연']) {
    fireEvent.change(draft, { target: { value: text } })
    await act(async () => { fireEvent.click(send) })
    expect(screen.getByText(text)).toBeTruthy()
  }
  expect(messages[1]?.message_id).not.toBe(messages[0]?.message_id)
  fireEvent.click(screen.getByRole('button', { name: '사연 확인' }))
  fireEvent.click(await screen.findByRole('button', { name: '이전 사연' }))
  await screen.findByText('첫 사연')
})

it('reconciles an ambiguous submission with an authoritative reply without clearing edited text', async () => {
  let message: Record<string, unknown> | undefined
  stub(call => {
    if (call.tool === 'media_message') {
      message = call.arguments.message as Record<string, unknown>
      throw new Error('response lost')
    }
    return message ? { ...snapshot, mail: { item: { ...letter, ...message, answer: '신청 감사합니다.',
      delivery: 'screen', state: 'answered' }, older: null, newer: null } } : snapshot
  }, commands, false)
  const screen = await openPlayer()
  const draft = await screen.findByRole('textbox') as HTMLTextAreaElement
  fireEvent.change(draft, { target: { value: '신청곡' } })
  fireEvent.click(screen.getByRole('button', { name: '질문 보내기' }))
  await screen.findByRole('alert')
  fireEvent.change(draft, { target: { value: '다음 요청' } })
  fireEvent.click(screen.getByRole('button', { name: '새로고침' }))
  await screen.findByText(/신청 감사합니다/)
  expect(draft.value).toBe('다음 요청')
  expect(screen.queryByRole('alert')).toBeNull()
})

it.each([401, 403])('clears private mail and drops a pending microphone grant on operator denial %d', async status => {
  const devices = Object.getOwnPropertyDescriptor(navigator, 'mediaDevices')
  let grant!: (stream: MediaStream) => void
  const pending = new Promise<MediaStream>(resolve => { grant = resolve })
  const getUserMedia = vi.fn(() => pending)
  const stop = vi.fn()
  const start = vi.fn()
  Object.defineProperty(navigator, 'mediaDevices', { configurable: true, value: { getUserMedia } })
  vi.stubGlobal('MediaRecorder', class { start() { start() } })
  try {
    const { fetch } = stub(() => ({ ...snapshot, mail: { item: letter, older: null, newer: null } }), commands, false)
    const screen = await openPlayer()
    await screen.findByText(letter.text)
    fireEvent.click(screen.getByRole('button', { name: '마이크' }))
    expect(getUserMedia).toHaveBeenCalledOnce()
    fetch.mockResolvedValueOnce(Response.json({ error: 'permission denied' }, { status }))
    fireEvent.click(screen.getByRole('button', { name: '새로고침' }))
    await screen.findByRole('alert')
    expect(screen.queryByText(letter.text)).toBeNull()
    expect(screen.queryByRole('textbox')).toBeNull()
    await act(async () => { grant({ getTracks: () => [{ stop }] } as unknown as MediaStream) })
    expect(start).not.toHaveBeenCalled()
    expect(stop).toHaveBeenCalledOnce()
  } finally {
    if (devices) Object.defineProperty(navigator, 'mediaDevices', devices)
    else Reflect.deleteProperty(navigator, 'mediaDevices')
  }
})
