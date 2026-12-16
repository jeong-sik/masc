// @vitest-environment jsdom
import { cleanup, render, waitFor } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { authSession, bumpSessionEpoch } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { isRuntimeResolvedGqlUrl } from '../../test-support/runtime-resolved-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { LanesTab } from './lanes-tab'

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  resourceCache.clearAll()
})

const row = (id: string) => ({
  runtimeId: id,
  transport: 'HTTP',
  status: 'REACHABLE',
  reachable: true,
  httpStatus: 200,
  latencyMs: 50,
  error: null,
  checkedAt: '2026-11-29T00:00:00Z',
})

// Which runtimes the lanes use comes from the runtime document. Without it
// every probe row would fall outside the lanes, so the list must not open on
// the lane band and show nothing.
it('opens the probe list on every runtime when the runtime document cannot be read', async () => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  bumpSessionEpoch()
  vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input) => {
    const url = new URL(String(input), window.location.origin)
    const json = (body: unknown, status = 200) =>
      new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } })
    if (isRuntimeResolvedGqlUrl(String(input))) return json({ error: 'down' }, 500)
    if (url.pathname === '/graphql' && url.searchParams.get('operationName') === 'LanesTabRuntimeProbeQuery') {
      return json({
        data: {
          runtimeProbe: {
            generatedAt: '2026-11-29T00:00:00Z',
            cacheTtlSec: 30,
            cacheAgeSec: 1,
            cacheHit: false,
            refreshState: 'FRESH',
            probe: {
              status: 'OK',
              probeOk: true,
              summary: { runtimes: 3, probed: 3, reachable: 3, failed: 0, skipped: 0, defaultRuntimeId: null },
              providers: [row('a.one'), row('a.two'), row('a.three')],
              errors: [],
              observations: [],
              limitations: [],
            },
          },
        },
      })
    }
    return json({})
  }))

  const view = render(html`<${RoutedScreen} screen=${LanesTab} subroute="lanes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
  const list = () => view.getByTestId('failover-probes-list')
  await waitFor(() => expect(list().textContent).toContain('a.three'))
  const on = view.getByRole('group', { name: '프로브 범위 필터' }).querySelector('button.on')
  expect(on?.textContent?.trim()).toBe('전체 (3)')
})
