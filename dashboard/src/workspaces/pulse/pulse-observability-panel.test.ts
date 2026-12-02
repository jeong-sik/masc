import { describe, expect, it, vi, beforeEach, afterEach } from 'vitest'
import { html } from 'htm/preact'
import { render, fireEvent, waitFor, cleanup } from '@testing-library/preact'
import {
  activeWorkspaceId,
  authSession,
  bumpSessionEpoch,
  resetAuthStateForTests,
  workspaceTargets,
} from '../../core/auth'
import { PulseObservabilityPanel } from './pulse-observability-panel'
import type { WorkspaceInspectPayload } from '../types'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

function makeDefaultHandler(overrides: Record<string, () => Response> = {}) {
  return (input: RequestInfo | URL, _init?: RequestInit) => {
    const url = typeof input === 'string' ? input : input.toString()
    for (const [needle, responder] of Object.entries(overrides)) {
      if (url.includes(needle)) return Promise.resolve(responder())
    }
    if (url.includes('/api/v1/dashboard/bootstrap')) {
      return Promise.resolve(jsonResponse({ status: 'ok', agents: [{ name: 'a1' }, { name: 'a2' }] }))
    }
    if (url.includes('/api/v1/dashboard/execution-trust')) {
      return Promise.resolve(jsonResponse({ generated_at: '2026-12-02T00:00:00Z', total: 4, keepers: [{ keeper: 'k1' }, { keeper: 'k2' }] }))
    }
    if (url.includes('/api/v1/dashboard/execution/publication')) {
      return Promise.resolve(jsonResponse({ generated_at: '2026-12-02T00:00:00Z' }))
    }
    if (url.includes('/api/v1/dashboard/telemetry/summary')) {
      return Promise.resolve(jsonResponse({
        generated_at: '2026-12-02T00:00:00Z',
        total_entries: 42,
        sources: [
          { source: 'tool_metric', entry_count: 30 },
          { source: 'agent_event', entry_count: 12 },
        ],
      }))
    }
    if (url.includes('/api/v1/dashboard/telemetry')) {
      return Promise.resolve(jsonResponse({
        generated_at: '2026-12-02T00:00:00Z',
        offset: 0,
        count: 20,
        entries: [{ source: 'tool_metric', ts_unix: 1_789_000_000 }],
      }))
    }
    return Promise.resolve(jsonResponse({ error: `unexpected url: ${url}` }, 404))
  }
}

beforeEach(() => {
  resetAuthStateForTests()
})

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  resetAuthStateForTests()
})

describe('PulseObservabilityPanel', () => {
  it('stays collapsed by default and emits zero HTTP requests until expanded', () => {
    const fetchMock = vi.fn(makeDefaultHandler())
    vi.stubGlobal('fetch', fetchMock)

    const { getByTestId, queryByTestId } = render(
      html`<${PulseObservabilityPanel} onInspect=${() => {}} />`,
    )

    const details = getByTestId('pulse-observability-disclosure') as HTMLDetailsElement
    expect(details.open).toBe(false)
    expect(queryByTestId('pulse-observability-grid')).toBeNull()
    expect(fetchMock).not.toHaveBeenCalled()
  })

  it('loads all 5 bridged observability endpoints on expand in single-user mode and opens inspector', async () => {
    const fetchMock = vi.fn(makeDefaultHandler())
    vi.stubGlobal('fetch', fetchMock)
    const inspected: WorkspaceInspectPayload[] = []

    const { getByTestId } = render(
      html`<${PulseObservabilityPanel} onInspect=${(payload: WorkspaceInspectPayload) => inspected.push(payload)} />`,
    )

    const details = getByTestId('pulse-observability-disclosure') as HTMLDetailsElement
    details.open = true
    fireEvent(details, new Event('toggle'))

    await waitFor(() => {
      expect(getByTestId('obs-bootstrap-value').textContent?.trim()).toBe('ok · agents 2')
      expect(getByTestId('obs-trust-value').textContent?.trim()).toBe('2 / 4 keepers')
      expect(getByTestId('obs-publication-value').textContent?.trim()).toBe('published · 2026-12-02T00:00:00Z')
      expect(getByTestId('obs-telemetry-summary-value').textContent?.trim()).toBe('2 sources · 42 entries')
      expect(getByTestId('obs-telemetry-feed-value').textContent?.trim()).toBe('1 / 20 rows')
    })

    const requestedUrls = fetchMock.mock.calls.map(([u]) => String(u))
    expect(requestedUrls).toEqual([
      '/api/v1/dashboard/bootstrap',
      '/api/v1/dashboard/execution-trust',
      '/api/v1/dashboard/execution/publication',
      '/api/v1/dashboard/telemetry/summary',
      '/api/v1/dashboard/telemetry?n=20',
    ])

    fireEvent.click(getByTestId('obs-inspect-btn'))
    expect(inspected).toHaveLength(1)
    expect(inspected[0]?.kind).toBe('observability')
  })

  it('routes through multi-account cookie transport and workspace baseUrl when signed in', async () => {
    workspaceTargets.value = [{ id: 'ws-alpha', label: 'Alpha', baseUrl: '/w/ws-alpha' }]
    activeWorkspaceId.value = 'ws-alpha'
    authSession.value = {
      kind: 'multi_account_signed_in',
      mode: 'multi_account',
      accountId: 'acct-1',
      email: 'op@example.com',
      displayName: 'Operator',
      role: 'admin',
      csrfToken: 'csrf-tok',
      authMethods: { google: true, github: false, dev_token: false },
      workspaceId: 'ws-alpha',
      readsSharedSource: false,
    }

    const fetchMock = vi.fn(makeDefaultHandler())
    vi.stubGlobal('fetch', fetchMock)

    const { getByTestId } = render(
      html`<${PulseObservabilityPanel} onInspect=${() => {}} />`,
    )

    const details = getByTestId('pulse-observability-disclosure') as HTMLDetailsElement
    details.open = true
    fireEvent(details, new Event('toggle'))

    await waitFor(() => {
      expect(getByTestId('obs-telemetry-summary-value').textContent?.trim()).toBe('2 sources · 42 entries')
      expect(getByTestId('obs-telemetry-feed-value').textContent?.trim()).toBe('1 / 20 rows')
    })

    expect(fetchMock.mock.calls).toHaveLength(5)
    for (const [url, init] of fetchMock.mock.calls) {
      expect(String(url)).toMatch(/^\/w\/ws-alpha\/api\/v1\/dashboard\//)
      expect((init as RequestInit | undefined)?.credentials).toBe('same-origin')
    }
  })

  it('isolates per-source failures via Promise.allSettled while rendering healthy sources', async () => {
    const fetchMock = vi.fn(
      makeDefaultHandler({
        '/api/v1/dashboard/execution-trust': () => jsonResponse({ error: 'temporary unavailable' }, 503),
      }),
    )
    vi.stubGlobal('fetch', fetchMock)

    const { getByTestId } = render(
      html`<${PulseObservabilityPanel} onInspect=${() => {}} />`,
    )

    const details = getByTestId('pulse-observability-disclosure') as HTMLDetailsElement
    details.open = true
    fireEvent(details, new Event('toggle'))

    await waitFor(() => {
      expect(getByTestId('obs-bootstrap-value').textContent?.trim()).toBe('ok · agents 2')
      expect(getByTestId('obs-trust-value').textContent?.trim()).toContain('조회 실패:')
      expect(getByTestId('obs-telemetry-summary-value').textContent?.trim()).toBe('2 sources · 42 entries')
    })
  })

  it('fences stale responses when sessionEpoch advances before requests resolve', async () => {
    let releaseBootstrap!: (res: Response) => void
    const fetchMock = vi.fn((input: RequestInfo | URL) => {
      const url = typeof input === 'string' ? input : input.toString()
      if (url.includes('/api/v1/dashboard/bootstrap')) {
        return new Promise<Response>((resolve) => {
          releaseBootstrap = resolve
        })
      }
      return makeDefaultHandler()(input)
    })
    vi.stubGlobal('fetch', fetchMock)

    const { getByTestId } = render(
      html`<${PulseObservabilityPanel} onInspect=${() => {}} />`,
    )

    const details = getByTestId('pulse-observability-disclosure') as HTMLDetailsElement
    details.open = true
    fireEvent(details, new Event('toggle'))

    await waitFor(() => {
      expect(fetchMock).toHaveBeenCalledTimes(5)
    })

    const staleRelease = releaseBootstrap
    bumpSessionEpoch()
    staleRelease(jsonResponse({ status: 'stale-workspace', agents: [{ name: 'leaked' }] }))

    await waitFor(() => {
      expect(fetchMock.mock.calls.length).toBeGreaterThanOrEqual(10)
    })
    expect(getByTestId('obs-bootstrap-value').textContent ?? '').not.toContain('stale-workspace')
  })
})
