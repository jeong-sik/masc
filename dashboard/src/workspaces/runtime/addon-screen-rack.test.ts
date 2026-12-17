// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, screen } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { LanesWorkspace } from '../lanes'
import { SCREEN_POLL_MS } from './addon-screen-facts'

beforeEach(() => {
  vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockReturnValue(null)
})

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
  vi.useRealTimers()
  resourceCache.clearAll()
  resetRelayEnvironmentForTest()
  resetAuthStateForTests()
})

function view(entityId: string) {
  return html`<${LanesWorkspace} subroute="addons" entityId=${entityId} onInspect=${vi.fn()} onNavigate=${vi.fn()} />`
}

function addonsPayload() {
  return {
    configuration: {
      directory: '/config', complete: true, issues: [],
      declarations: [{
        id: 'table', source_path: '/config/table.toml', enabled: true, instance_id: 'table-worker',
        desired_revision: 'rev', source_revision: 'src', application: { kind: 'applied', instance_id: 'table-worker' },
      }],
    },
    instances: [{
      instance_id: 'table-worker', incarnation: 'table-worker', addon_id: 'trpg-table', run_id: 'trpg-table',
      title: 'TRPG table', revision: 'r1', observation_seq: 1, rows_count: 1, action_schema: null,
      runtime_presence: 'live', phase: { kind: 'attached' },
      package: { presentation: { description: null, readings: [], screen: { lane: 'trpg/screen' } } },
    }],
    rows: [], coverage: [],
  }
}

function slicePayload() {
  return {
    instance_id: 'table-worker', observation_seq: 1, complete: true, coverage: [],
    rows: [{
      id: 'table-worker/1/line-1', lane_id: 'table-worker/trpg/screen', observed_at: 1,
      fields: { line: 1, text: 'TRPG table', ink: 'cyan' },
    }],
  }
}

it('does not watch a fallback installation for an unknown address until it is explicitly selected', async () => {
  authSession.value = makeSignedInSession()
  const sliceReads: string[] = []
  vi.stubGlobal('fetch', async (input: RequestInfo | URL) => {
    const url = new URL(String(input), 'http://localhost')
    if (url.pathname === '/api/v1/lane-addons') return Response.json(addonsPayload())
    if (url.pathname === '/api/v1/lane-addons/asks') return Response.json({ asks: [] })
    if (url.pathname === '/api/v1/lane-addons/slice') {
      sliceReads.push(url.href)
      return Response.json(slicePayload())
    }
    return Response.json({})
  })

  const { container } = render(view('gone'))
  await screen.findByTestId('addon-address-missing')
  expect(screen.queryByTestId('addon-screen-card')).toBeNull()
  expect(sliceReads).toEqual([])

  fireEvent.click(container.querySelector('button[data-module-id="table"]')!)
  await screen.findByTestId('addon-screen-card')
  expect(sliceReads).toHaveLength(1)
})

it('removes a fallback screen and aborts its outstanding read when the addressed installation is lost', async () => {
  authSession.value = makeSignedInSession()
  let finish!: (response: Response) => void
  const sliceReads: string[] = []
  const signals: AbortSignal[] = []
  vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(String(input), 'http://localhost')
    if (url.pathname === '/api/v1/lane-addons') return Response.json(addonsPayload())
    if (url.pathname === '/api/v1/lane-addons/asks') return Response.json({ asks: [] })
    if (url.pathname === '/api/v1/lane-addons/slice') {
      sliceReads.push(url.href)
      if (init?.signal) signals.push(init.signal)
      return new Promise<Response>(resolve => { finish = resolve })
    }
    return Response.json({})
  })

  const { rerender } = render(view('table'))
  await screen.findByTestId('addon-screen-card')
  await vi.waitFor(() => expect(signals).toHaveLength(1))

  rerender(view('gone'))
  await screen.findByTestId('addon-address-missing')
  expect(screen.queryByTestId('addon-screen-card')).toBeNull()
  expect(signals[0]!.aborted).toBe(true)

  vi.useFakeTimers()
  await act(async () => finish(Response.json(slicePayload())))
  await act(async () => { await vi.advanceTimersByTimeAsync(SCREEN_POLL_MS * 2) })
  expect(screen.queryByTestId('addon-screen')).toBeNull()
  expect(sliceReads).toHaveLength(1)
})
