import { act, cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, currentSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { makeSignedInSession } from '../../test-support/auth-session'
import { html } from '../../lib/html'
import { AddonPlaybar } from './addon-playbar'
import type { LaneAddonInstanceRow } from './types'

const instance: LaneAddonInstanceRow = {
  instance_id: 'selected', incarnation: 'selected', addon_id: 'listening-room', title: 'Listening room',
  revision: 'installed', run_id: 'room', phase: { kind: 'attached' }, runtime_presence: 'live',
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

function stub(handler: (call: Call) => Promise<unknown> | unknown, tools = commands, effects = true) {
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
      ...(body.arguments.tool === 'media_playbar' ? { 'io.github.jeong-sik/masc.observation-effect': 'reads_only' } : {}) })
  })
  vi.stubGlobal('fetch', fetch)
  return { calls, headers, fetch }
}

function mount(selected = instance) {
  return render(html`<${AddonPlaybar} instance=${selected} epoch=${currentSessionEpoch()} />`)
}

it('waits for a deliberate refresh when a private read could wake Patchbay', async () => {
  const { calls } = stub(() => snapshot, commands, false)
  const screen = mount()
  const refresh = await screen.findByRole('button', { name: '새로고침' })
  expect(calls).toHaveLength(0)
  fireEvent.click(refresh)
  await screen.findByText('Moonlight · Quartet')
  await act(async () => { document.dispatchEvent(new Event('visibilitychange')) })
  expect(calls).toHaveLength(1)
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
  const screen = mount()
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

it('rejects untrusted links and never applies a late private link after a workspace change', async () => {
  let later: ((value: unknown) => void) | undefined
  let omitLink = true
  stub(call => {
    if (call.tool === 'media_playbar') return snapshot
    if (omitLink) return { request_id: 'episode', listener_url: 'https://example.org/' }
    return new Promise(resolve => { later = resolve })
  })
  const screen = mount()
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

it('treats unknown playback states as unreadable and keeps stop available during a receipt outage', async () => {
  let down = false
  stub(() => down ? { protocol: snapshot.protocol, active: true, request_id: 'episode', phase: 'receipt_unavailable' }
    : { ...snapshot, phase: 'future-state' })
  const screen = mount()
  await screen.findByRole('alert')
  expect(screen.queryByRole('button', { name: '방송 중지' })).toBeNull()
  down = true
  fireEvent.click(screen.getByRole('button', { name: '새로고침' }))
  await screen.findByRole('button', { name: '방송 중지' })
  expect(screen.queryByRole('button', { name: '곡 건너뛰기' })).toBeNull()
})
