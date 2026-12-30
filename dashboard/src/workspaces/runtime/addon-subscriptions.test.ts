import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache, sessionEpoch } from '../../core'
import { html } from '../../lib/html'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import { isLaneAddonsRelayUrl, laneAddonsRelayData } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { readLaneAddons } from './addon-address'
import { rackOf } from './addon-rack'
import {
  decodeSubscriptionConfig, reachesKeeper, saveRequest, subscribedKeepers, linkSubscriptions, subscriptionState, withSubscription,
  withSubscriptionMoved, withSubscriptionWake, withoutSubscription,
} from './addon-subscriptions'
import { AddonsTab } from './addons-tab'
import type { LaneAddonDeclaration, LaneAddonInstanceRow } from './types'

const subscription = (keeper: string, run: string, installation: string, output = 'changes', wake = false) =>
  ({ keeper_name: keeper, run_id: run, installation_id: installation, output_id: output, wake })

const reading = (over: Record<string, unknown> = {}) =>
  ({ instance_id: 'w-documents', after_sequence: 2, latest_sequence: 5, new_observations: true, replaced: false, ...over })

function inspectAnswer(over: Record<string, unknown> = {}) {
  const read = subscription('sensei', 'study', 'documents')
  const lost = subscription('deshi', 'study', 'gone')
  return {
    source_path: '/cfg/lane-subscriptions.toml', source_revision: 'a'.repeat(64),
    subscriptions: [read, lost, subscription('sensei', 'study', 'documents', 'summary')],
    // The server lists reader states in its own order; they are matched by what they name.
    reader_states: [{ subscription: lost, unavailable: 'subscribed installation unavailable' }, { subscription: read, ...reading() }],
    ...over,
  }
}

describe('decodeSubscriptionConfig', () => {
  it('reads each subscription with what the server says of its reader', () => {
    const config = decodeSubscriptionConfig(inspectAnswer())
    expect(config.sourceRevision).toBe('a'.repeat(64))
    expect(config.entries).toEqual([
      {
        subscription: { keeperName: 'sensei', runId: 'study', installationId: 'documents', outputId: 'changes', wake: false },
        reading: { kind: 'reading', instanceId: 'w-documents', afterSequence: 2, latestSequence: 5, newObservations: true, replaced: false },
      },
      {
        subscription: { keeperName: 'deshi', runId: 'study', installationId: 'gone', outputId: 'changes', wake: false },
        reading: { kind: 'unavailable', reason: 'subscribed installation unavailable' },
      },
      // No reader state came for this one: unknown, which is neither read nor unavailable.
      { subscription: { keeperName: 'sensei', runId: 'study', installationId: 'documents', outputId: 'summary', wake: false }, reading: null },
    ])
  })

  it('reads a configuration that has no file yet, and refuses an answer it cannot read', () => {
    expect(decodeSubscriptionConfig({ source_path: '/cfg/x.toml', source_revision: null, subscriptions: [], reader_states: [] }))
      .toEqual({ sourceRevision: null, entries: [] })
    expect(() => decodeSubscriptionConfig({})).toThrow()
    expect(() => decodeSubscriptionConfig(inspectAnswer({ source_revision: 7 }))).toThrow()
    expect(() => decodeSubscriptionConfig(inspectAnswer({ subscriptions: [{ keeper_name: 'sensei' }] }))).toThrow()
    expect(() => decodeSubscriptionConfig(inspectAnswer({
      reader_states: [{ subscription: subscription('sensei', 'study', 'documents'), ...reading({ new_observations: 'yes' }) }],
    }))).toThrow()
    expect(() => decodeSubscriptionConfig(inspectAnswer({
      subscriptions: [{ keeper_name: 'sensei', run_id: 'study', installation_id: 'documents', output_id: 'changes', wake: 'yes' }],
    }))).toThrow()
    // Omitted wake defaults to false; explicit wake=true is preserved.
    const mixed = decodeSubscriptionConfig({
      source_path: '/cfg/x.toml', source_revision: null,
      subscriptions: [
        { keeper_name: 'a', run_id: 'r', installation_id: 'i', output_id: 'o' },
        { keeper_name: 'b', run_id: 'r', installation_id: 'i', output_id: 'o', wake: true },
      ],
      reader_states: [],
    })
    expect(mixed.entries.map((e) => e.subscription.wake)).toEqual([false, true])
  })
})

describe('linkSubscriptions', () => {
  const declaration = (id: string, instanceId: string | null): LaneAddonDeclaration => ({
    id, source_path: `/cfg/${id}.toml`, enabled: true, instance_id: instanceId, source_revision: `src-${id}`, desired_revision: `rev-${id}`,
    application: instanceId === null ? { kind: 'inactive' } : { kind: 'applied', instance_id: instanceId }, title: null, ui_category: null,
  })
  const worker = (id: string, run: string, visibility: Record<string, unknown> = { kind: 'shared' }): LaneAddonInstanceRow => ({
    instance_id: `w-${id}`, addon_id: id, title: id, revision: 'r1', incarnation: 'i1', run_id: run, runtime_presence: 'live',
    phase: { kind: 'attached' }, observation_seq: 1, rows_count: 0, action_schema: null,
    configuration: { id, source_path: `/cfg/${id}.toml`, revision: `rev-${id}` },
    binding: { sources: [] }, visibility,
    package: { outputs: { changes: {} }, exported_tools: [], contributions: ['observe'], refresh_policy: 'every_hint', model_access: 'disabled' },
  })

  it('puts a subscription beside the module of the installation and run it names, and beside none otherwise', () => {
    const rack = rackOf({
      configuration: { directory: '/cfg', complete: true, issues: [], declarations: [declaration('documents', 'w-documents'), declaration('idle', null)] },
      instances: [worker('documents', 'study')], rows: [], coverage: [],
    }, [])
    const config = decodeSubscriptionConfig({
      source_path: '/cfg/lane-subscriptions.toml', source_revision: 'b'.repeat(64),
      subscriptions: [subscription('sensei', 'study', 'documents'), subscription('deshi', 'study', 'documents'), subscription('sensei', 'other-run', 'documents'), subscription('sensei', 'study', 'nowhere')],
      reader_states: [
        { subscription: subscription('sensei', 'study', 'documents'), ...reading() },
        { subscription: subscription('deshi', 'study', 'documents'), ...reading({ after_sequence: 5, new_observations: false }) },
        { subscription: subscription('sensei', 'other-run', 'documents'), unavailable: 'subscribed installation unavailable' },
      ],
    })
    const links = linkSubscriptions(rack, config)
    expect(links.map((link) => [link.subscription.keeperName, link.subscription.runId, link.moduleId, subscriptionState(link)])).toEqual([
      ['sensei', 'study', 'documents', 'unread'],
      ['deshi', 'study', 'documents', 'read'],
      // The run is part of the name: the same installation in another run is not this module.
      ['sensei', 'other-run', null, 'unavailable'],
      ['sensei', 'study', null, 'unknown'],
    ])
    expect(subscribedKeepers(links)).toEqual(['sensei', 'deshi'])
  })

  it('does not take the operator\'s reading for a Keeper that may not read the module', () => {
    const rack = rackOf({
      configuration: { directory: '/cfg', complete: true, issues: [], declarations: [declaration('private', 'w-private'), declaration('mine', 'w-mine')] },
      instances: [worker('private', 'study', { kind: 'operator' }), worker('mine', 'study', { kind: 'keeper', keeper: 'sensei' })], rows: [], coverage: [],
    }, [])
    // The server answers an inspect with the operator's access: every reading here says "readable".
    const names = [subscription('sensei', 'study', 'private'), subscription('sensei', 'study', 'mine'), subscription('deshi', 'study', 'mine')]
    const links = linkSubscriptions(rack, decodeSubscriptionConfig({
      source_path: '/cfg/lane-subscriptions.toml', source_revision: 'd'.repeat(64),
      subscriptions: names, reader_states: names.map((name) => ({ subscription: name, ...reading({ instance_id: `w-${name.installation_id}` }) })),
    }))
    expect(links.map((link) => [link.subscription.keeperName, link.moduleId, subscriptionState(link), reachesKeeper(link)])).toEqual([
      ['sensei', 'private', 'keeper_cannot_read', false],
      ['sensei', 'mine', 'unread', true],
      ['deshi', 'mine', 'keeper_cannot_read', false],
    ])
  })

  it('excludes unconfirmed readings from reachable Keepers even when sequence numbers match', () => {
    const rack = rackOf({
      configuration: { directory: '/cfg', complete: true, issues: [], declarations: [declaration('documents', 'w-documents')] },
      instances: [worker('documents', 'study')], rows: [], coverage: [],
    }, [])
    const name = subscription('sensei', 'study', 'documents')
    const previous = reading({ instance_id: 'before', after_sequence: 1, latest_sequence: 1, new_observations: false })
    const [link] = linkSubscriptions(rack, decodeSubscriptionConfig(inspectAnswer({
      subscriptions: [name], reader_states: [{ subscription: name, ...previous }],
    })))
    expect(subscriptionState(link!)).toBe('unknown')
    expect(reachesKeeper(link!)).toBe(false)
    expect(link!.reading).toBeNull()
  })

  it('puts a subscription beside a module that has no worker record, whose run it cannot check', () => {
    const rack = rackOf({
      configuration: { directory: '/cfg', complete: true, issues: [], declarations: [declaration('idle', null)] },
      instances: [], rows: [], coverage: [],
    }, [])
    const [link] = linkSubscriptions(rack, decodeSubscriptionConfig({
      source_path: '/cfg/lane-subscriptions.toml', source_revision: 'e'.repeat(64),
      subscriptions: [subscription('sensei', 'study', 'idle')],
      reader_states: [{ subscription: subscription('sensei', 'study', 'idle'), unavailable: 'subscribed installation unavailable' }],
    }))
    expect(link).toMatchObject({ moduleId: 'idle', runUnknown: true, keeperMayRead: null })
  })
})

describe('saving subscriptions', () => {
  const config = decodeSubscriptionConfig({
    source_path: '/cfg/lane-subscriptions.toml', source_revision: 'c'.repeat(64),
    subscriptions: [subscription('sensei', 'study', 'documents'), subscription('deshi', 'study', 'documents')], reader_states: [],
  })
  const held = config.entries.map((entry) => entry.subscription)

  it('sends the whole configuration with the revision it was read at', () => {
    const added = { keeperName: 'kohai', runId: 'study', installationId: 'documents', outputId: 'summary', wake: true }
    const next = withSubscription(config, added)
    expect(next).toEqual([...held, added])
    expect(saveRequest(config, next ?? [])).toEqual({
      operation: 'save', expected_source_revision: 'c'.repeat(64),
      subscriptions: [subscription('sensei', 'study', 'documents'), subscription('deshi', 'study', 'documents'), subscription('kohai', 'study', 'documents', 'summary', true)],
    })
    // A configuration without a file has no revision to name.
    expect(saveRequest({ sourceRevision: null, entries: [] }, [added])).toEqual({
      operation: 'save', subscriptions: [subscription('kohai', 'study', 'documents', 'summary', true)],
    })
    // Toggling wake updates only the matching 4-tuple identity.
    const toggled = withSubscriptionWake(config, held[0]!, true)
    expect(toggled.map((s) => [s.keeperName, s.wake])).toEqual([['sensei', true], ['deshi', false]])
  })

  it('makes one subscription name another run, and leaves one where the Keeper already subscribes there', () => {
    const left = decodeSubscriptionConfig({
      source_path: '/cfg/lane-subscriptions.toml', source_revision: 'f'.repeat(64),
      subscriptions: [
        subscription('sensei', 'old', 'documents'), subscription('deshi', 'old', 'documents'), subscription('deshi', 'study', 'documents'),
        { ...subscription('sensei', 'old', 'documents'), output_id: 'summary' },
      ],
      reader_states: [],
    })
    const at = (keeperName: string, runId: string, outputId = 'changes', wake = false) =>
      ({ keeperName, runId, installationId: 'documents', outputId, wake })
    // Only the one named moves: the same Keeper's subscription to another output of the module stays where it is.
    expect(withSubscriptionMoved(left, at('sensei', 'old'), 'study')).toEqual([
      at('sensei', 'study'), at('deshi', 'old'), at('deshi', 'study'), at('sensei', 'old', 'summary'),
    ])
    // deshi subscribes there already: the one that is moved and the one that is there are one.
    expect(withSubscriptionMoved(left, at('deshi', 'old'), 'study')).toEqual([at('sensei', 'old'), at('deshi', 'study'), at('sensei', 'old', 'summary')])
  })

  it.each([false, true])('keeps the destination wake=%s in either file order', (wake) => {
    const old = subscription('sensei', 'old', 'documents', 'changes', !wake)
    const target = subscription('sensei', 'study', 'documents', 'changes', wake)
    for (const subscriptions of [[old, target], [target, old]]) {
      const file = decodeSubscriptionConfig({ source_revision: 'a'.repeat(64), subscriptions, reader_states: [] })
      const from = file.entries.find(entry => entry.subscription.runId === 'old')!.subscription
      expect(saveRequest(file, withSubscriptionMoved(file, from, 'study')).subscriptions).toEqual([target])
      expect(saveRequest(file, withSubscriptionMoved(file, from, 'old')).subscriptions).toEqual(subscriptions)
    }
  })

  it('does not add a subscription that is there, and removes exactly the one named', () => {
    expect(withSubscription(config, { keeperName: 'sensei', runId: 'study', installationId: 'documents', outputId: 'changes', wake: false })).toBeNull()
    expect(withSubscription(config, { keeperName: 'sensei', runId: 'study', installationId: 'documents', outputId: 'changes', wake: true })).toBeNull()
    // Another output, run, installation or Keeper is another subscription.
    expect(withSubscription(config, { keeperName: 'sensei', runId: 'other', installationId: 'documents', outputId: 'changes', wake: false })).toHaveLength(3)
    expect(withoutSubscription(config, { keeperName: 'sensei', runId: 'study', installationId: 'documents', outputId: 'changes', wake: false }))
      .toEqual([{ keeperName: 'deshi', runId: 'study', installationId: 'documents', outputId: 'changes', wake: false }])
    expect(withoutSubscription(config, { keeperName: 'sensei', runId: 'study', installationId: 'documents', outputId: 'summary', wake: false })).toEqual(held)
  })
})

describe('AddonsTab subscription reads and saves', () => {
  const originalFetch = globalThis.fetch

  beforeEach(() => {
    resetAuthStateForTests()
    resetShellStateForTests()
    resourceCache.clearAll()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })

  afterEach(() => {
    cleanup()
    vi.restoreAllMocks()
    globalThis.fetch = originalFetch
    resourceCache.clearAll()
    resetShellStateForTests()
    resetAuthStateForTests()
  })

  const json = (body: unknown, status = 200) =>
    new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
  const rackPayload = (instanceId = 'w-documents') => ({
    configuration: {
      directory: '/cfg', complete: true, issues: [],
      declarations: [{
        id: 'documents', source_path: '/cfg/documents.toml', enabled: true, instance_id: instanceId,
        source_revision: 'src-documents', desired_revision: 'rev-documents',
        application: { kind: 'applied', instance_id: instanceId }, title: null, ui_category: null,
      }],
    },
    instances: [{
      instance_id: instanceId, addon_id: 'documents', title: 'Documents', revision: 'r1', incarnation: 'i1',
      run_id: 'study', runtime_presence: 'live', phase: { kind: 'attached' }, observation_seq: 1, rows_count: 0,
      action_schema: null,
      configuration: { id: 'documents', source_path: '/cfg/documents.toml', revision: 'rev-documents' },
      binding: { sources: [] }, visibility: { kind: 'shared' },
      package: { outputs: { changes: {} }, exported_tools: [], contributions: ['observe'], refresh_policy: 'every_hint', model_access: 'disabled' },
    }],
    rows: [],
    coverage: [],
  })

  it.each([false, true])('holds back a previous worker’s reading across replacement (stale reply %s)', async (stale) => {
    const name = subscription('sensei', 'study', 'documents')
    let worker = 'first'
    let inspections = 0
    let answer = () => {}
    const held = new Promise<void>(resolve => { answer = resolve })
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isLaneAddonsRelayUrl(url)) return json(laneAddonsRelayData(rackPayload(worker)))
      if (url.startsWith('/api/v1/lane-addons/asks')) return json({ asks: [] })
      if (url.startsWith('/api/v1/lane-addons/subscriptions')) {
        inspections++
        const initial = worker === 'first'
        if (!initial) await held
        return json(inspectAnswer({
          subscriptions: [name],
          reader_states: [{ subscription: name, ...reading({
            instance_id: stale ? 'first' : worker, after_sequence: initial ? 1 : 0, latest_sequence: 1,
            new_observations: !initial, replaced: !initial,
          }) }],
        }))
      }
      return json({})
    }) as typeof fetch
    const { container } = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const row = () => container.querySelector('[data-testid="addon-module-facts"] [data-subscriber="sensei"]')
    const state = () => row()?.getAttribute('data-subscription')
    await waitFor(() => expect(container.querySelector('button[data-module-id="documents"]')).not.toBeNull())
    fireEvent.click(container.querySelector('button[data-module-id="documents"]')!)
    await waitFor(() => expect(state()).toBe('read'))
    expect(inspections).toBe(1)
    worker = 'replacement'
    const readRack = () => act(async () => { await readLaneAddons('manual') })
    await readRack()
    await waitFor(() => expect(inspections).toBe(2))
    expect(state()).toBe('unknown')
    expect(row()?.textContent).not.toContain('1/1')
    expect(container.querySelector('[data-effect="keeper_reads"]')).toBeNull()
    await readRack()
    await act(async () => { answer() })
    await waitFor(() => expect(resourceCache.isFetching('runtime:lane-subscriptions')).toBe(false))
    await readRack()
    expect(state()).toBe(stale ? 'unknown' : 'unread')
    if (!stale) expect(row()?.textContent).toContain('0/1')
    expect(inspections).toBe(2)
  })

  it('inspects once when a live attachment follows an unavailable reading between workers', async () => {
    const name = subscription('sensei', 'study', 'documents')
    let live = false
    let inspections = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isLaneAddonsRelayUrl(url)) return json(laneAddonsRelayData(live ? rackPayload() : {
        configuration: { directory: '/cfg', complete: true, issues: [], declarations: [] },
        instances: [], rows: [], coverage: [],
      }))
      if (url.startsWith('/api/v1/lane-addons/asks')) return json({ asks: [] })
      if (url.startsWith('/api/v1/lane-addons/subscriptions')) {
        inspections++
        const state = live ? reading() : { unavailable: 'between workers' }
        return json(inspectAnswer({ subscriptions: [name], reader_states: [{ subscription: name, ...state }] }))
      }
      return json({})
    }) as typeof fetch
    const { container } = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    await screen.findByTestId('addon-rack-dangling-subscription')
    expect(inspections).toBe(1)
    live = true
    await act(async () => { await readLaneAddons('manual') })
    await waitFor(() => expect(inspections).toBe(2))
    fireEvent.click(container.querySelector('button[data-module-id="documents"]')!)
    await waitFor(() => expect(container.querySelector('[data-subscriber="sensei"][data-subscription="unread"]')).not.toBeNull())
    await act(async () => { await readLaneAddons('manual') })
    expect(inspections).toBe(2)
  })

  it.each(['same', 'moved', 'unreadable', 'refusal', 'lost'])('only resaves the exact visible revision with an explicit click (%s)', async mode => {
    const saves: Array<{ expected_source_revision: string; subscriptions: unknown[] }> = []
    let reads = 0
    const visible = 'b'.repeat(64)
    const payload = rackPayload()
    const worker = payload.instances[0]!
    const inspected = vi.fn()
    const active = { ...payload, instances: [{ ...worker, stopping: false, package: { ...worker.package, action_tool: 'lane_act',
      contributions: ['observe', 'act'] }, action_schema: { type: 'object', title: '문서 내보내기',
        properties: { kind: { type: 'string', const: 'export' } }, required: ['kind'] } }] }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isLaneAddonsRelayUrl(url)) return json(laneAddonsRelayData(active))
      if (url === '/api/v1/lane-addons/actions') {
        const action = JSON.parse(String(init?.body))
        return json({ ...action, incarnation: action.expected_incarnation, state: 'confirmed', result: {} })
      }
      if (url.startsWith('/api/v1/lane-addons/asks')) return json({ asks: [] })
      if (!url.startsWith('/api/v1/lane-addons/subscriptions')) return json({})
      const body = JSON.parse(String(init?.body ?? '{}'))
      if (body.operation === 'save') {
        saves.push(body)
        if (mode === 'lost') throw new TypeError('lost')
        if (mode === 'refusal') return json({ error: 'revision conflict' }, 400)
        return json(inspectAnswer({ source_revision: visible, subscriptions: body.subscriptions,
          write: { published: true, durability: saves.length === 1 ? 'unconfirmed' : 'durable' } }))
      }
      ++reads
      if (!saves.length) return json(inspectAnswer())
      if (mode === 'unreadable' && reads === 2) return json({ error: 'offline' }, 503)
      return json(inspectAnswer({ source_revision: mode === 'moved' && reads === 2 ? 'c'.repeat(64) : visible,
        subscriptions: saves[0]!.subscriptions, reader_states: [] }))
    }) as typeof fetch
    render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${inspected} />`)
    fireEvent.click(await screen.findByRole('button', { name: 'Keeper deshi의 changes 구독 삭제' }))
    await waitFor(() => expect(reads).toBeGreaterThan(1))
    await waitFor(() => expect(screen.queryByRole('button', { name: 'Keeper deshi의 changes 구독 삭제' })).toBeNull())
    const retry = () => screen.queryByRole('button', { name: '현재 구독 다시 저장' }) as HTMLButtonElement | null
    const warning = () => screen.queryByText(/디스크 반영을 확인하지 못했습니다/)
    await waitFor(() => expect(resourceCache.isFetching('runtime:lane-subscriptions')).toBe(false))
    expect(saves).toHaveLength(1)
    expect(shellToasts.value).toEqual([])
    if (mode === 'same') {
      await waitFor(() => expect(retry()?.disabled).toBe(false))
      // Keep role="alert" strictly on text so the interactive retry button stays outside the alert live region.
      const noticeAlert = screen.getByRole('alert')
      expect(noticeAlert.textContent).toContain('디스크 반영을 확인하지 못했습니다')
      expect(noticeAlert.querySelectorAll('button')).toHaveLength(0)
      expect(noticeAlert.contains(retry()!)).toBe(false)
      // Confirming another action clears its own feedback, never the pending subscription receipt.
      fireEvent.click(document.querySelector('button[data-module-id="documents"]')!)
      const form = await screen.findByTestId('addon-action-form')
      const fold = form.closest('details')!
      if (!fold.open) fireEvent.click(fold.querySelector('summary')!)
      const send = await screen.findByRole('button', { name: '문서 내보내기' }) as HTMLButtonElement
      expect(send.disabled).toBe(false)
      fireEvent.click(send)
      await waitFor(() => expect(inspected).toHaveBeenCalledWith(expect.objectContaining({
        kind: 'addon_action_receipt', data: expect.objectContaining({
          state: 'confirmed', instance_id: worker.instance_id, action: { kind: 'export' },
        }),
      })))
      expect(retry()?.disabled).toBe(false)
      expect(saves).toHaveLength(1)
      fireEvent.click(retry()!)
      await waitFor(() => expect(shellToasts.value.at(-1)?.tone).toBe('success'))
      expect(saves[1]).toEqual({ operation: 'save', expected_source_revision: visible, subscriptions: saves[0]!.subscriptions })
      expect(retry()).toBeNull()
      expect(warning()).toBeNull()
    } else if (mode === 'moved' || mode === 'unreadable') {
      expect(retry()).toBeNull()
      if (mode === 'moved') await waitFor(() => expect(warning()).toBeNull())
      else expect(warning()).toBeTruthy()
      // This read returns the published hash again. Only a failed read could have kept it pending.
      fireEvent.click(screen.getByRole('button', { name: '새로고침' }))
      await waitFor(() => expect(reads).toBe(3))
      await waitFor(() => expect(resourceCache.isFetching('runtime:lane-subscriptions')).toBe(false))
      if (mode === 'moved') {
        expect(warning()).toBeNull()
        expect(retry()).toBeNull()
      } else {
        await waitFor(() => expect(retry()?.disabled).toBe(false))
        expect(warning()).toBeTruthy()
      }
      expect(saves).toHaveLength(1)
    } else {
      expect(retry()).toBeNull()
      if (mode === 'refusal') expect(screen.getByRole('alert').textContent).toContain('구독을 저장하지 못했습니다')
      if (mode === 'lost') expect(screen.getByRole('alert').textContent).toContain('저장 여부를 확인하지 못했습니다')
    }
  })

  it.each(['durable', 'unconfirmed'])('keeps the newest save locked through its reread (%s)', async durability => {
    const pendingSaves: Array<(res: Response) => void> = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (isLaneAddonsRelayUrl(url)) return json(laneAddonsRelayData(rackPayload()))
      if (url.startsWith('/api/v1/lane-addons/asks')) return json({ asks: [] })
      if (url.startsWith('/api/v1/lane-addons/subscriptions')) {
        const body = JSON.parse(String(init?.body ?? '{}')) as { readonly operation?: string }
        if (body.operation === 'save') {
          return await new Promise<Response>((resolve) => { pendingSaves.push(resolve) })
        }
        return json(inspectAnswer())
      }
      return json({})
    }) as typeof fetch

    render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const removeBtn1 = await screen.findByRole('button', { name: 'Keeper deshi의 changes 구독 삭제' }) as HTMLButtonElement
    expect(removeBtn1.disabled).toBe(false)

    // Request 1 starts and locks subscription controls.
    fireEvent.click(removeBtn1)
    await waitFor(() => expect(pendingSaves).toHaveLength(1))
    expect(removeBtn1.disabled).toBe(true)

    // Toggle canUseAddons true -> false -> true within the SAME sessionEpoch.
    const epochBefore = sessionEpoch.peek()
    act(() => { authSession.value = makePlayerSession() })
    act(() => { authSession.value = makeSignedInSession({ role: 'admin' }) })
    expect(sessionEpoch.peek()).toBe(epochBefore)

    // Request 2 starts after access returns and locks the fresh controls.
    const removeBtn2 = await screen.findByRole('button', { name: 'Keeper deshi의 changes 구독 삭제' }) as HTMLButtonElement
    expect(removeBtn2.disabled).toBe(false)
    fireEvent.click(removeBtn2)
    await waitFor(() => expect(pendingSaves).toHaveLength(2))
    expect(removeBtn2.disabled).toBe(true)

    // Stale Request 1 fails while Request 2 is still in flight: must NOT unlock controls or show stale error.
    await act(async () => {
      pendingSaves[0]!(json({ error: 'stale conflict' }, 409))
      await new Promise((r) => setTimeout(r, 0))
    })
    expect(removeBtn2.disabled).toBe(true)
    fireEvent.click(removeBtn2)
    expect(pendingSaves).toHaveLength(2)
    expect(screen.queryByRole('alert')).toBeNull()
    expect(shellToasts.value).toEqual([])

    // The visible write is always reread. Only a durable one announces success.
    await act(async () => {
      pendingSaves[1]!(json({ ...inspectAnswer(), write: { published: true, durability } }))
    })
    await waitFor(() => expect(removeBtn2.disabled).toBe(false))
    if (durability === 'durable') expect(shellToasts.value.at(-1)?.tone).toBe('success')
    else {
      expect(shellToasts.value).toEqual([])
      expect(screen.getByRole('alert')).toBeTruthy()
    }
    expect(pendingSaves).toHaveLength(2)
  })
})
