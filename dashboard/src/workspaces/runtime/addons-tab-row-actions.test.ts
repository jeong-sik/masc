// A row action from the list the server sends to the request it takes, through the Add-ons tab.

import { webcrypto } from 'node:crypto'
import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests, resourceCache } from '../../core'
import * as observer from '../../core/observer'
import { html } from '../../lib/html'
import { resetShellStateForTests } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { RoutedScreen } from '../../test-support/routed-screen'
import { isLaneAddonsRelayUrl, laneAddonsRelayData } from '../../test-support/lane-addons-graphql'
import { AddonsTab } from './addons-tab'
import { actionBook, ActionReceipts } from './addon-action-receipts'

interface RequestBody {
  instance_id: string
  expected_incarnation: string
  request_id: string
  action: Record<string, unknown>
}
const receipt = (req: RequestBody, state: string) => Response.json({
  ...req, incarnation: req.expected_incarnation, state, result: state === 'confirmed' ? { count: 1 } : null,
})

const absent = (req: RequestBody) => ({
  error: 'unknown action request', code: 'lane_action_not_recorded',
  instance_id: req.instance_id, incarnation: req.expected_incarnation, request_id: req.request_id,
})

const text = { type: 'string', minLength: 1 }
const rack = {
  configuration: { directory: '/ws/.masc/lane-addons', complete: true, issues: [], declarations: [] },
  instances: [{
    instance_id: 'quiz-1', addon_id: 'operator-quiz', title: 'Operator quiz', revision: 'a'.repeat(64), incarnation: 'n1',
    run_id: 'run', runtime_presence: 'live', stopping: false, phase: { kind: 'attached' }, observation_seq: 1, rows_count: 1,
    action_schema: { type: 'object', properties: { action: { type: 'object', oneOf: [{
      type: 'object', additionalProperties: false, required: ['kind', 'ask_id', 'question_id', 'note'],
      properties: { kind: { type: 'string', const: 'dispute' }, ask_id: text, question_id: text, note: text },
    }] } } },
    package: { presentation: { description: null, readings: [], actions: [{
      lane_id: 'quiz/questions', label: 'Dispute this grade', fixed: { kind: 'dispute' },
      from_row: { ask_id: ['dispute', 'ask_id'], question_id: ['dispute', 'question_id'] },
    }] } },
    row_actions: [{ index: 0, offered: { branch: 0, human: [{ name: 'note', required: true }] } }],
  }],
  rows: [{
    id: 'r1', lane_id: 'quiz-1/quiz/questions', kind: 'event', title: 'Answered', observed_at: 1, subject_id: 's/q-1',
    clock: null, actor: null, fields: { dispute: { ask_id: 'ask-1', question_id: 'q-1' } }, evidence: [], related_ids: [],
  }],
  coverage: [],
}

describe('a row action in the Add-ons tab', () => {
  const originalFetch = globalThis.fetch
  const listeners = new Set<observer.ObserverListener>()

  beforeEach(() => {
    resetAuthStateForTests()
    vi.stubGlobal('crypto', webcrypto)
    resetShellStateForTests()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
    vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
      listeners.add(listener)
      return () => { listeners.delete(listener) }
    })
  })

  afterEach(() => {
    cleanup()
    sessionStorage.clear()
    bumpSessionEpoch()
    vi.unstubAllGlobals()
    vi.restoreAllMocks()
    listeners.clear()
    globalThis.fetch = originalFetch
    resourceCache.clearAll()
    resetShellStateForTests()
    resetAuthStateForTests()
  })

  function host(reply: (method: 'POST' | 'GET', input: RequestBody) => Response) {
    const posts: RequestBody[] = []
    const lookups: string[] = []
    const lookupWorkers: Array<string | null> = []
    globalThis.fetch = vi.fn(async (url: RequestInfo | URL, init?: RequestInit) => {
      if (init?.method === 'POST') {
        const body: RequestBody = JSON.parse(String(init.body))
        posts.push(body)
        return reply('POST', body)
      }
      const query = new URL(String(url), 'https://example.test').searchParams
      const id = query.get('request_id')!
      lookups.push(id)
      lookupWorkers.push(query.get('instance_id'))
      return reply('GET', posts.find(p => p.request_id === id)!)
    }) as typeof fetch
    const instance = { ...rack.instances[0]!, runtime_presence: 'live' as const }
    const book = actionBook(instance)!
    const send = () => book.send(instance, { kind: 'increment' }, () => true)
    return { posts, lookups, lookupWorkers, instance, send }
  }

  it.each([false, true])('issues a new increment after an acknowledged queue entry settles (refresh %s)', async refresh => {
    const { posts, lookups, instance, send } = host((method, req) =>
      receipt(req, method === 'POST' ? 'queued' : 'confirmed'))
    const draw = (seq: number) => html`<${ActionReceipts} instance=${{ ...instance, observation_seq: seq }} inspect=${vi.fn()} />`
    const view = render(draw(1))
    await act(async () => { await send() })
    if (refresh) {
      view.rerender(draw(2))
      await waitFor(() => expect(JSON.stringify(sessionStorage)).not.toContain(posts[0]!.request_id))
    }
    await act(async () => { await send() })
    expect(lookups).toEqual([posts[0]!.request_id])
    expect(posts).toHaveLength(2)
    expect(posts[1]!.request_id).not.toBe(posts[0]!.request_id)
    expect(posts[0]!.action).toEqual(posts[1]!.action)
  })

  it.each(['worker', 'incarnation'])('leaves a replaced %s for manual recovery despite repeated updates', async change => {
    let missing = true
    const { posts, lookups, lookupWorkers, instance } = host((method, req) => {
      if (method === 'POST') return receipt(req, 'queued')
      if (missing) return Response.json({ error: 'retired worker' }, { status: 400 })
      return receipt(req, 'confirmed')
    })
    const saved = { ...instance, configuration: { id: 'quiz', revision: 'first' } }
    const next = { ...saved, instance_id: change === 'worker' ? 'quiz-2' : saved.instance_id, incarnation: 'n2' }
    await actionBook(saved)!.send(saved, { kind: 'increment' }, () => true)
    // The same installation is back after a reload. Only the previous request's coordinates survived.
    bumpSessionEpoch()
    const draw = (worker: typeof saved, seq: number) =>
      html`<${ActionReceipts} instance=${{ ...worker, observation_seq: seq }} inspect=${vi.fn()} />`
    const view = render(draw(next, 1))
    await act(async () => view.rerender(draw(next, 2)))
    expect(lookups).toEqual([])
    fireEvent.click(screen.getByRole('button', { name: '결과 조회' }))
    await screen.findByText(/retired worker/)
    await act(async () => view.rerender(draw(next, 3)))
    expect(lookupWorkers).toEqual([saved.instance_id])
    expect(lookups).toEqual([posts[0]!.request_id])
    expect(JSON.stringify(sessionStorage)).toContain(posts[0]!.request_id)
    missing = false
    view.rerender(draw(saved, 4))
    await waitFor(() => expect(JSON.stringify(sessionStorage)).not.toContain(posts[0]!.request_id))
    expect(lookupWorkers).toEqual([saved.instance_id, saved.instance_id])
    expect(lookups).toEqual([posts[0]!.request_id, posts[0]!.request_id])
    expect(posts).toHaveLength(1)
  })

  it('does not silently accept the previous running action as a second execution', async () => {
    const { posts, send } = host((method, req) => receipt(req, method === 'POST' ? 'queued' : 'running'))
    await send()
    expect((await send()).kind).toBe('refused')
    expect(posts).toHaveLength(1)
  })

  it.each([400, 404, 409])('retains the same ID across a lost runtime response (HTTP %i) and reload', async status => {
    const { posts, lookups, instance, send } = host((method, req) => method === 'POST'
      ? Response.json({ error: 'cannot publish receipt' }, { status })
      : receipt(req, 'confirmed'))
    const first = await send()
    const requestId = posts[0]!.request_id
    expect(first).toEqual({ kind: 'unconfirmed', requestId, reason: `HTTP ${status} · cannot publish receipt` })
    expect(JSON.stringify(sessionStorage)).not.toContain('cannot publish receipt')
    bumpSessionEpoch()
    const next = await actionBook(instance)!.send(instance, { kind: 'increment' }, () => true)
    expect(next).toMatchObject({ kind: 'accepted', requestId, recovered: true })
    expect(lookups).toEqual([requestId])
    expect(posts).toHaveLength(1)
  })

  it('shows the original 400 alongside the scoped absence without repeating the input', async () => {
    const { posts, lookups, instance, send } = host((method, req) => method === 'POST'
      ? Response.json({ error: 'missing lane field' }, { status: 400 })
      : Response.json(absent(req), { status: 404 }))
    await send()
    render(html`<${ActionReceipts} instance=${instance} inspect=${vi.fn()} />`)
    expect(screen.getByText(/HTTP 400 · missing lane field/)).toBeDefined()
    fireEvent.click(screen.getByRole('button', { name: '결과 조회' }))
    await screen.findByText(/HTTP 404 · unknown action request/)
    expect(screen.getByText(/HTTP 400 · missing lane field/)).toBeDefined()
    expect(lookups).toEqual([posts[0]!.request_id])
    expect(posts).toHaveLength(1)
  })

  it('retains the host ID for a refusal before the worker decoded the action', async () => {
    const { posts, instance, send } = host((_, req) => Response.json({
      ...req, incarnation: req.expected_incarnation, state: 'failed_before_effect',
      result: { request_id: null, reason: 'missing action context' },
    }))
    expect(await send()).toMatchObject({ kind: 'accepted', requestId: posts[0]!.request_id })
    render(html`<${ActionReceipts} instance=${instance} inspect=${vi.fn()} />`)
    expect(screen.getByText('missing action context')).toBeDefined()
    expect(screen.queryByRole('button', { name: '추적 종료' })).toBeNull()
    expect(JSON.stringify(sessionStorage)).not.toContain(posts[0]!.request_id)
  })

  it('keeps an explicit pre-dispatch denial editable without looking up a missing request', async () => {
    let first = true
    const { posts, lookups, send } = host((_, req) => {
      if (!first) return receipt(req, 'queued')
      first = false
      return Response.json({ error: 'body too large' }, { status: 413 })
    })
    expect((await send()).kind).toBe('refused')
    expect((await send()).kind).toBe('accepted')
    expect(lookups).toEqual([])
    expect(posts[0]!.request_id).not.toBe(posts[1]!.request_id)
  })

  it('recovers a POST that never arrived with one request ID, but never retries on a status read', async () => {
    let lost = true
    const { posts, lookups, instance, send } = host((method, req) => {
      if (method === 'GET') return Response.json(absent(req), { status: 404 })
      if (lost) { lost = false; throw new TypeError('offline') }
      return receipt(req, 'queued')
    })
    expect((await send()).kind).toBe('unconfirmed')
    render(html`<${ActionReceipts} instance=${instance} inspect=${vi.fn()} />`)
    fireEvent.click(screen.getByRole('button', { name: '결과 조회' }))
    await screen.findByText(/unknown action request/)
    expect(posts).toHaveLength(1)
    await act(async () => { expect((await send()).kind).toBe('accepted') })
    expect(posts).toEqual([posts[0], posts[0]])
    expect(lookups).toEqual([posts[0]!.request_id, posts[0]!.request_id])
  })

  it('keeps the original request through ambiguous and mismatched status reads', async () => {
    const notFound = (body: unknown) => Response.json(body, { status: 404 })
    const confirmed = (req: RequestBody) => ({ ...req, incarnation: req.expected_incarnation, state: 'confirmed', result: { count: 1 } })
    const ambiguous: ((req: RequestBody) => Response)[] = [
      () => Response.json({ error: 'storage failed' }, { status: 400 }),
      req => Response.json(absent(req), { status: 400 }),
      () => notFound({ error: 'not found' }),
      req => notFound({ ...absent(req), instance_id: 'other' }),
      req => notFound({ ...absent(req), incarnation: 'other' }),
      req => notFound({ ...absent(req), request_id: 'other' }),
      req => notFound({ ...absent(req), state: 'confirmed' }),
      req => new Response(`{"code":"read_failed",${JSON.stringify(absent(req)).slice(1)}`,
        { status: 404, headers: { 'Content-Type': 'application/json' } }),
      req => Response.json(confirmed(req), { status: 202 }),
      req => Response.json({ ...confirmed(req), ok: false }),
      req => Response.json({ ...confirmed(req), result: { request_id: 'another' } }),
      req => Response.json({ ...confirmed(req), result: { request_id: null, reason: 'wrong stage' } }),
      req => Response.json({ ...confirmed(req), state: 'failed_before_effect', result: { reason: 'invalid', request_id: 'other' } }),
      req => Response.json({ ...confirmed(req), state: 'failed_before_effect', result: { reason: 'invalid', request_id: null, ok: true } }),
      req => Response.json({ ...confirmed(req), state: 'failed_before_effect', result: { success: true } }),
      req => Response.json({ ...confirmed(req), state: 'failed_before_effect', result: 'failed' }),
      req => Response.json({ ...confirmed(req), state: 'running' }),
      req => Response.json({ ...confirmed(req), state: 'queued' }),
    ]
    const pending = [...ambiguous]
    const { posts, lookups, send } = host((method, req) => {
      if (method === 'POST') throw new TypeError('lost post')
      return pending.shift()?.(req) ?? Response.json(confirmed(req))
    })
    expect((await send()).kind).toBe('unconfirmed')
    const requestId = posts[0]!.request_id
    for (let step = 0; step < ambiguous.length; step++) {
      expect(await send()).toEqual({ kind: 'unconfirmed', requestId })
      expect(posts).toHaveLength(1)
      expect(lookups.at(-1)).toBe(requestId)
    }
    expect(await send()).toMatchObject({ kind: 'accepted', requestId, recovered: true })
    expect(posts).toHaveLength(1)
  })

  it('never resubmits a queued action on a later missing receipt', async () => {
    const { posts, send } = host((method, req) => method === 'POST'
      ? receipt(req, 'queued')
      : Response.json(absent(req), { status: 404 }))
    expect((await send()).kind).toBe('accepted')
    expect((await send()).kind).toBe('unconfirmed')
    expect(posts).toHaveLength(1)
  })

  it('requires explicit confirmation to stop tracking an unknown outcome before a new request', async () => {
    const { posts, instance, send } = host((method, req) =>
      receipt(req, method === 'POST' ? 'outcome_unknown' : 'failed_before_effect'))
    await send()
    render(html`<${ActionReceipts} instance=${instance} inspect=${vi.fn()} />`)
    fireEvent.click(screen.getByRole('button', { name: '결과 조회' }))
    await screen.findByText(/요청과 일치하는 영수증을 확인하지 못했습니다/)
    const confirm = vi.fn<() => boolean>().mockReturnValueOnce(false).mockReturnValueOnce(true)
    vi.stubGlobal('confirm', confirm)
    const dismiss = screen.getByRole('button', { name: '추적 종료' })
    fireEvent.click(dismiss)
    expect((await send()).kind).toBe('refused')
    expect(posts).toHaveLength(1)
    fireEvent.click(dismiss)
    expect(confirm).toHaveBeenCalledTimes(2)
    expect(JSON.stringify(sessionStorage)).not.toContain(posts[0]!.request_id)
    await act(async () => { await send() })
    expect(posts).toHaveLength(2)
    expect(posts[1]!.request_id).not.toBe(posts[0]!.request_id)
  })

  it.each([true, false])('requires manual review after a reload without a digest (can read %s)', async readable => {
    vi.stubGlobal('crypto', { randomUUID: () => webcrypto.randomUUID() })
    const { posts, instance, send } = host((method, req) => {
      if (method === 'GET') return readable ? receipt(req, 'confirmed') : Response.json({ error: 'starting' }, { status: 503 })
      if (req.action.kind === 'increment') throw new TypeError('offline')
      return receipt(req, 'queued')
    })
    await send()
    bumpSessionEpoch()
    const next = () => actionBook(instance)!.send(instance, { kind: 'reset' }, () => true)
    expect((await next()).kind).toBe('refused')
    render(html`<${ActionReceipts} instance=${instance} inspect=${vi.fn()} />`)
    fireEvent.click(screen.getByRole('button', { name: '결과 조회' }))
    await screen.findByText(readable ? /요청과 일치하는 영수증을 확인하지 못했습니다/ : /starting/)
    vi.stubGlobal('confirm', () => true)
    fireEvent.click(screen.getByRole('button', { name: '추적 종료' }))
    await act(async () => { expect((await next()).kind).toBe('accepted') })
    expect(posts.map(post => post.action.kind)).toEqual(['increment', 'reset'])
  })

  it.each([false, true])('keeps the form through a failed refresh and handles a lost reply (%s)', async (loseReply) => {
    let failing = false
    let failedReads = 0
    const sent: { instance_id: string; request_id: string; expected_incarnation: string; action: unknown }[] = []
    const checked: string[][] = []
    const json = (body: unknown, status = 200) =>
      new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isLaneAddonsRelayUrl(url)) {
        if (failing) failedReads += 1
        return failing ? json({ error: 'unavailable' }, 503) : json(laneAddonsRelayData(rack))
      }
      if (url.startsWith('/api/v1/lane-addons/actions')) {
        if (init?.method === 'POST') {
          sent.push(JSON.parse(String(init.body)))
          if (loseReply) throw new TypeError('connection lost after accepting the action')
        } else {
          const params = new URL(url, 'https://example.test').searchParams
          checked.push([params.get('instance_id')!, params.get('request_id')!])
        }
        const first = sent[0]!
        const receipt = { ...first, incarnation: first.expected_incarnation, state: 'confirmed', result: { dispute: 'received' } }
        if (checked.length === 1) return json({ ...receipt, incarnation: 'other-worker' })
        return json(receipt)
      }
      if (url.startsWith('/api/v1/lane-addons/asks')) return json({ asks: [] })
      if (url.startsWith('/api/v1/lane-addons/subscriptions')) return json({ revision: 'e'.repeat(64), source_revision: null, subscriptions: [] })
      return json({})
    }) as typeof fetch
    const onInspect = vi.fn()
    render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${onInspect} />`)

    const list = await screen.findByTestId('addon-row-actions', undefined, { timeout: 5000 })
    fireEvent.click(list.querySelector('li button')!)
    const dialog = screen.getByRole('dialog')
    const note = dialog.querySelector<HTMLInputElement>('[name="note"]')!
    const send = dialog.querySelector<HTMLButtonElement>('.btn-primary')!
    fireEvent.input(note, { target: { value: 'typed' } })

    // What one commit does: the cache drops the list, and the tab reads it again.
    const refresh = async () => {
      const data = { type: 'workspace_dataset_changed', dataset: 'lane_addons', instance_id: 'quiz-1' }
      await act(async () => {
        resourceCache.invalidateTopic('lane_addon')
        for (const listener of [...listeners]) listener({ id: null, event: 'message', data, raw: JSON.stringify(data) })
      })
    }
    failing = true
    await refresh()
    await waitFor(() => expect(failedReads).toBeGreaterThan(0), { timeout: 5000 })
    await waitFor(() => expect(send.disabled).toBe(true), { timeout: 5000 })
    failing = false
    await refresh()
    await waitFor(() => expect(send.disabled).toBe(false), { timeout: 5000 })
    expect(note.isConnected && note.value).toBe('typed')

    fireEvent.click(send)
    if (loseReply) {
      await waitFor(() => expect(sent).toHaveLength(1))
      await waitFor(() => expect(send.disabled).toBe(false))
      expect(note.isConnected && note.value).toBe('typed')
      expect(JSON.stringify(sessionStorage)).not.toContain('typed')
      expect(JSON.stringify(sessionStorage)).toContain(sent[0]!.request_id)
      fireEvent.click(send)
      await waitFor(() => expect(checked).toHaveLength(1))
      await waitFor(() => expect(send.disabled).toBe(false))
      expect(note.isConnected && note.value).toBe('typed')
      // The transport session restarts. Only coordinates and a digest survived.
      cleanup()
      bumpSessionEpoch()
      resourceCache.clearAll()
      render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${onInspect} />`)
      const check = await screen.findByRole('button', { name: '결과 조회' }, { timeout: 5000 })
      fireEvent.click(check)
      await waitFor(() => expect(checked).toHaveLength(2))
      await waitFor(() => expect(JSON.stringify(sessionStorage)).not.toContain(sent[0]!.request_id))
      expect(checked).toEqual([['quiz-1', sent[0]!.request_id], ['quiz-1', sent[0]!.request_id]])
    }
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull())
    expect(sent).toEqual([{
      instance_id: 'quiz-1', expected_incarnation: 'n1', request_id: expect.any(String),
      action: { kind: 'dispute', ask_id: 'ask-1', question_id: 'q-1', note: 'typed' },
    }])
    expect(onInspect).not.toHaveBeenCalled()
    fireEvent.click(await screen.findByRole('button', { name: '영수증 보기' }))
    expect(onInspect).toHaveBeenCalledWith(expect.objectContaining({
      subtitle: sent[0]!.request_id,
      data: expect.objectContaining({ result: { dispute: 'received' } }),
    }))
  })
})
