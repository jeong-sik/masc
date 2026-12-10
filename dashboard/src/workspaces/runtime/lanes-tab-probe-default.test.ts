// @vitest-environment jsdom
import { cleanup, render, waitFor } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { authSession, bumpSessionEpoch } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { makeSignedInSession } from '../../test-support/auth-session'
import { LanesTab } from './lanes-tab'

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  resourceCache.clearAll()
})

const row = (id: string) => ({
  runtime_id: id,
  provider_id: 'openai',
  provider_display_name: 'OpenAI',
  model_id: id,
  protocol: 'openai',
  runtime_kind: 'http',
  transport: 'http',
  status: 'reachable',
  reachable: true,
  http_status: 200,
  latency_ms: 50,
  error: null,
  checked_at: '2026-11-29T00:00:00Z',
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
    if (url.pathname === '/api/v1/runtime/resolved') return json({ error: 'down' }, 500)
    if (url.pathname === '/api/v1/dashboard/runtime-probe') {
      return json({
        generated_at: '2026-11-29T00:00:00Z',
        cache_ttl_sec: 30,
        cache_age_sec: 1,
        cache_hit: false,
        refresh_state: 'fresh',
        probe: {
          status: 'ok',
          probe_ok: true,
          checked_at: '2026-11-29T00:00:00Z',
          summary: { runtimes: 3, probed: 3, reachable: 3, failed: 0, skipped: 0, default_runtime_id: null },
          providers: [row('a.one'), row('a.two'), row('a.three')],
          errors: [],
          observations: [],
          limitations: [],
        },
      })
    }
    return json({})
  }))

  const view = render(html`<${LanesTab} subroute="lanes" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`)
  const list = () => view.getByTestId('failover-probes-list')
  await waitFor(() => expect(list().textContent).toContain('a.three'))
  const on = view.getByRole('group', { name: '프로브 범위 필터' }).querySelector('button.on')
  expect(on?.textContent?.trim()).toBe('전체 (3)')
})
