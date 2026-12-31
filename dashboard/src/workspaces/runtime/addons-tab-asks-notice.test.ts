// The Add-ons tab reads the Add-ons' questions again on the `installation_asks` notice (RFC #60285 §3.4),
// and only them: the rack itself is not read again. A Gate queue notice reads nothing.

import { act, cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { WORK_READ_COALESCE_MS } from '../../config/constants'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import * as observer from '../../core/observer'
import { html } from '../../lib/html'
import { resetShellStateForTests } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { RoutedScreen } from '../../test-support/routed-screen'
import { isLaneAddonsRelayUrl, laneAddonsRelayData } from '../../test-support/lane-addons-graphql'
import { AddonsTab } from './addons-tab'
import { LANE_ADDONS_CACHE_KEY, type LaneAddonsPayload } from './types'

function jsonRes(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
}

describe('the Add-on questions read', () => {
  const originalFetch = globalThis.fetch
  const listeners = new Set<observer.ObserverListener>()

  beforeEach(() => {
    resetAuthStateForTests()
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
    vi.useRealTimers()
    vi.restoreAllMocks()
    listeners.clear()
    globalThis.fetch = originalFetch
    resourceCache.clearAll()
    resetShellStateForTests()
    resetAuthStateForTests()
  })

  it('publishes slow reads during a sustained stream and catches up once it stops', async () => {
    let change = 0
    let active = 0
    let peak = 0
    let inspections = 0
    const reads: number[] = []
    const visible = () => {
      const entry = resourceCache.peek<LaneAddonsPayload>(LANE_ADDONS_CACHE_KEY)
      return entry?.kind === 'value' ? entry.data.configuration?.directory : null
    }
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (isLaneAddonsRelayUrl(url)) {
        const revision = change
        reads.push(revision)
        peak = Math.max(peak, ++active)
        if (revision > 0) await new Promise(resolve => setTimeout(resolve, 700))
        active--
        return jsonRes(laneAddonsRelayData({
          configuration: {
            directory: `/cfg/${revision}`, complete: true, issues: [],
            declarations: [{
              id: 'documents', source_path: '/cfg/documents.toml', enabled: false, instance_id: null,
              source_revision: 'src', desired_revision: 'rev', application: { kind: 'inactive' },
              title: 'Documents', ui_category: null,
            }],
          },
          instances: [], rows: [], coverage: [],
        }))
      }
      if (url.startsWith('/api/v1/lane-addons/subscriptions')) {
        inspections++
        return jsonRes({ source_revision: null, subscriptions: [], reader_states: [] })
      }
      if (url.startsWith('/api/v1/lane-addons/asks')) return jsonRes({ asks: [] })
      return jsonRes({})
    }) as typeof fetch
    const view = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const filter = await view.findByTestId('addon-filter-input') as HTMLInputElement
    filter.focus()
    fireEvent.input(filter, { target: { value: 'documents' } })
    expect(visible()).toBe('/cfg/0')
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout', 'Date'] })
    const data = { type: 'workspace_dataset_changed', dataset: 'lane_addons', instance_id: 'busy' }
    const frame = { id: null, event: 'message', data, raw: JSON.stringify(data) }
    for (let i = 0; i < 60; i++) {
      await act(async () => {
        change++
        resourceCache.invalidateTopics(observer.extractObserverTopics(frame))
        for (const listener of [...listeners]) listener(frame)
        await vi.advanceTimersByTimeAsync(100)
      })
      if (i === 3) expect(reads.at(-1)).toBe(4)
    }
    expect(visible()).toMatch(/^\/cfg\/[1-9]/)
    expect(visible()).not.toBe('/cfg/60')
    await act(async () => { await vi.advanceTimersByTimeAsync(2000) })
    expect(visible()).toBe('/cfg/60')
    expect(view.getByTestId('addon-filter-input')).toBe(filter)
    expect(document.activeElement).toBe(filter)
    expect(filter.value).toBe('documents')
    expect(reads.filter(revision => revision === 60)).toHaveLength(1)
    expect(peak).toBe(1)
    expect(active).toBe(0)
    expect(inspections).toBe(1)
  })

  it('reads the questions once on the installation asks notice, and not on a Gate queue notice', async () => {
    const notice = (topic: string) => {
      const data = { type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic, scope: ['workspace'] }
      for (const listener of [...listeners]) listener({ id: null, event: 'message', data, raw: JSON.stringify(data) })
    }
    let asksReads = 0
    let rackReads = 0
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/lane-addons/asks')) {
        asksReads += 1
        return jsonRes({ asks: [] })
      }
      if (isLaneAddonsRelayUrl(url)) {
        rackReads += 1
        return jsonRes(laneAddonsRelayData({
          configuration: { directory: '/ws/.masc/lane-addons', complete: true, issues: [], declarations: [] },
          instances: [],
          rows: [],
          coverage: [],
        }))
      }
      if (url.startsWith('/api/v1/lane-addons/subscriptions')) return jsonRes({ revision: 'e'.repeat(64), source_revision: null, subscriptions: [] })
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) return jsonRes({ ok: false, error: 'not attached' }, 503)
      return jsonRes({})
    }) as typeof fetch
    // Longer than the tab's 350 ms refresh wait.
    const settle = () => act(async () => { await vi.advanceTimersByTimeAsync(WORK_READ_COALESCE_MS + 50) })

    try {
      vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
      render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
      await settle()
      expect(asksReads).toBeGreaterThan(0)
      const asksBefore = asksReads
      const rackBefore = rackReads

      act(() => { notice('gate_queue') })
      await settle()
      expect(asksReads).toBe(asksBefore)

      // What the server sends for one change to the questions
      // (server_dashboard_observation_broadcast.ml, Gate Installation_asks).
      act(() => {
        notice('installation_asks')
        notice('gate_tool_events')
      })
      await settle()
      expect(asksReads).toBe(asksBefore + 1)
      expect(rackReads).toBe(rackBefore)
    } finally {
      vi.useRealTimers()
    }
  })

  it('supports / focus, rack filtering, Escape clear, and IME-safe KeyJ/KeyK module stepping', async () => {
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      if (url.startsWith('/api/v1/lane-addons/asks')) return jsonRes({ asks: [] })
      if (url.startsWith('/api/v1/lane-addons/subscriptions')) return jsonRes({ revision: 'e'.repeat(64), source_revision: null, subscriptions: [] })
      if (url.startsWith('/api/v1/dashboard/browser-lane/clients')) return jsonRes({ ok: false, error: 'not attached' }, 503)
      if (isLaneAddonsRelayUrl(url)) {
        return jsonRes(laneAddonsRelayData({
          configuration: {
            directory: '/ws/.masc/lane-addons',
            complete: true,
            issues: [],
            declarations: [
              {
                id: 'docs-lane',
                source_path: '/ws/.masc/lane-addons/docs-lane.toml',
                enabled: true,
                instance_id: 'inst-docs',
                source_revision: 'src-docs',
                desired_revision: 'rev-docs',
                application: { kind: 'applied', instance_id: 'inst-docs' },
                title: 'Docs Reader',
                ui_category: 'analysis',
              },
              {
                id: 'music-lane',
                source_path: '/ws/.masc/lane-addons/music-lane.toml',
                enabled: true,
                instance_id: 'inst-music',
                source_revision: 'src-music',
                desired_revision: 'rev-music',
                application: { kind: 'applied', instance_id: 'inst-music' },
                title: 'Music Studio',
                ui_category: 'analysis',
              },
            ],
          },
          instances: [
            {
              instance_id: 'inst-docs',
              addon_id: 'docs-lane',
              title: 'Docs Reader',
              revision: 'r1',
              incarnation: 'i1',
              run_id: 'alpha-run',
              runtime_presence: 'live',
              phase: { kind: 'attached' },
              observation_seq: 1,
              rows_count: 2,
              action_schema: null,
              configuration: { id: 'docs-lane', source_path: '/ws/.masc/lane-addons/docs-lane.toml', revision: 'rev-docs' },
              binding: { sources: [] },
              visibility: { kind: 'shared' },
              package: { outputs: {}, exported_tools: [], contributions: ['observe'], refresh_policy: 'every_hint', model_access: 'disabled' },
            },
            {
              instance_id: 'inst-music',
              addon_id: 'music-lane',
              title: 'Music Studio',
              revision: 'r1',
              incarnation: 'i1',
              run_id: 'beta-run',
              runtime_presence: 'live',
              phase: { kind: 'attached' },
              observation_seq: 2,
              rows_count: 5,
              action_schema: null,
              configuration: { id: 'music-lane', source_path: '/ws/.masc/lane-addons/music-lane.toml', revision: 'rev-music' },
              binding: { sources: [] },
              visibility: { kind: 'shared' },
              package: { outputs: {}, exported_tools: [], contributions: ['observe'], refresh_policy: 'every_hint', model_access: 'disabled' },
            },
          ],
          rows: [],
          coverage: [],
        }))
      }
      return jsonRes({})
    }) as typeof fetch

    const view = render(html`<${RoutedScreen} screen=${AddonsTab} onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
    const input = await view.findByTestId('addon-filter-input') as HTMLInputElement
    expect(view.getByTestId('addon-filter-count').textContent).toBe('2개')

    // `/` focuses the Add-on filter input.
    const slash = new KeyboardEvent('keydown', { key: '/', bubbles: true, cancelable: true })
    window.dispatchEvent(slash)
    expect(slash.defaultPrevented).toBe(true)
    expect(document.activeElement).toBe(input)

    // Filter down to a single module.
    await act(async () => {
      fireEvent.input(input, { target: { value: 'beta-run' } })
    })
    expect(view.getByTestId('addon-filter-count').textContent).toBe('1 / 2')
    expect(view.container.querySelectorAll('.rack-module')).toHaveLength(1)
    expect(view.container.querySelector('[data-module-id="music-lane"]')).not.toBeNull()

    // Non-matching query displays formal empty-match copy.
    await act(async () => {
      fireEvent.input(input, { target: { value: 'does-not-exist' } })
    })
    expect(view.getByTestId('addon-rack-no-match').textContent).toBe('조건에 맞는 모듈이 없습니다.')

    // Escape clears and blurs.
    await act(async () => {
      fireEvent.keyDown(input, { key: 'Escape' })
    })
    expect(input.value).toBe('')
    expect(document.activeElement).not.toBe(input)
    expect(view.container.querySelectorAll('.rack-module')).toHaveLength(2)

    // KeyJ / KeyK steps across visible rack modules using event.code (IME-safe).
    const docs = view.container.querySelector<HTMLButtonElement>('[data-module-id="docs-lane"]')!
    const music = view.container.querySelector<HTMLButtonElement>('[data-module-id="music-lane"]')!
    docs.focus()
    await act(async () => {
      docs.dispatchEvent(new KeyboardEvent('keydown', { code: 'KeyJ', key: 'ㅓ', bubbles: true, cancelable: true }))
    })
    expect(document.activeElement).toBe(music)
    expect(view.container.querySelector('[data-module-id="music-lane"]')?.getAttribute('aria-pressed')).toBe('true')
    expect(view.container.querySelector('[data-module-id="music-lane"]')?.getAttribute('data-kbd-cursor')).toBe('true')

    await act(async () => {
      music.dispatchEvent(new KeyboardEvent('keydown', { code: 'KeyK', key: 'ㅏ', bubbles: true, cancelable: true }))
    })
    expect(document.activeElement).toBe(docs)
    expect(view.container.querySelector('[data-module-id="docs-lane"]')?.getAttribute('aria-pressed')).toBe('true')
  })
})
