// @vitest-environment jsdom
import { act, cleanup, fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { PatchbayWebhookTunnelStrip } from './patchbay-webhook-tunnel-strip'
import { PatchbayWebhooksDrawer } from './patchbay-webhooks-drawer'

const TUNNEL_PATH = '/api/v1/lane-addons/webhook-tunnel'
const REFRESH_MS = 10_000

const providers = [
  { id: 'cloudflared', label: 'Cloudflare Quick Tunnel', installed: true, install_hint: 'brew install cloudflared' },
  { id: 'tailscale_funnel', label: 'Tailscale Funnel', installed: false, install_hint: 'https://tailscale.com/download' },
]

const stopped = {
  state: 'stopped',
  provider: null,
  public_origin: null,
  configured_public_origin: null,
  effective_public_origin: null,
  effective_source: 'none',
  local_target: null,
  started_at: null,
  last_error: null,
  scope: 'POST /api/v1/lane-webhooks/<installation>/<binding>',
  available_providers: providers,
}

const running = {
  ...stopped,
  state: 'running',
  provider: 'cloudflared',
  public_origin: 'https://example-tunnel.trycloudflare.com',
  effective_public_origin: 'https://example-tunnel.trycloudflare.com',
  effective_source: 'tunnel',
  local_target: 'http://127.0.0.1:8936',
  started_at: 1_765_000_000,
}

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } })
}

/** A server whose tunnel is `live` until a test says otherwise. Records each
 *  request as `METHOD path`. */
function installTunnelServer(initial: { live: boolean }) {
  const server = { live: initial.live, requests: [] as string[] }
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(String(input), 'http://127.0.0.1:8935')
    const method = init?.method ?? 'GET'
    server.requests.push(`${method} ${url.pathname}`)
    if (method === 'GET' && url.pathname === TUNNEL_PATH) return jsonResponse(server.live ? running : stopped)
    if (method === 'POST' && url.pathname === `${TUNNEL_PATH}/start`) {
      server.live = true
      return jsonResponse(running)
    }
    if (method === 'POST' && url.pathname === `${TUNNEL_PATH}/stop`) {
      server.live = false
      return jsonResponse(stopped)
    }
    return jsonResponse({}, 404)
  }) as typeof fetch
  return server
}

async function settle() {
  await act(async () => {
    await Promise.resolve()
    await Promise.resolve()
    await Promise.resolve()
  })
}

describe('PatchbayWebhookTunnelStrip', () => {
  const realFetch = globalThis.fetch

  beforeEach(() => {
    resetAuthStateForTests()
    authSession.value = makeSignedInSession()
  })

  afterEach(() => {
    cleanup()
    vi.useRealTimers()
    globalThis.fetch = realFetch
  })

  it('opens the tunnel outside the wizard when it is stopped', async () => {
    const server = installTunnelServer({ live: false })
    const view = render(html`<${PatchbayWebhookTunnelStrip} />`)
    await settle()

    expect(view.getByTestId('pb-wh-tunnel-strip').getAttribute('data-state')).toBe('stopped')
    fireEvent.click(view.getByTestId('pb-wh-tunnel-start'))
    await settle()

    expect(server.requests).toContain(`POST ${TUNNEL_PATH}/start`)
    expect(view.getByTestId('pb-wh-tunnel-strip').getAttribute('data-state')).toBe('running')
    expect(view.getByTestId('pb-wh-tunnel-strip').textContent).toContain(running.public_origin)
  })

  it('closes a running tunnel outside the wizard', async () => {
    const server = installTunnelServer({ live: true })
    const view = render(html`<${PatchbayWebhookTunnelStrip} />`)
    await settle()

    fireEvent.click(view.getByTestId('pb-wh-tunnel-stop'))
    await settle()

    expect(server.requests).toContain(`POST ${TUNNEL_PATH}/stop`)
    expect(view.getByTestId('pb-wh-tunnel-strip').getAttribute('data-state')).toBe('stopped')
  })

  it('notices a tunnel that died without anyone pressing a button', async () => {
    vi.useFakeTimers()
    const server = installTunnelServer({ live: true })
    const view = render(html`<${PatchbayWebhookTunnelStrip} />`)
    await act(async () => {
      await vi.advanceTimersByTimeAsync(0)
    })
    expect(view.getByTestId('pb-wh-tunnel-strip').getAttribute('data-state')).toBe('running')

    server.live = false
    await act(async () => {
      await vi.advanceTimersByTimeAsync(REFRESH_MS)
    })

    expect(view.getByTestId('pb-wh-tunnel-strip').getAttribute('data-state')).toBe('stopped')
  })

  it('is on the Webhook tab of the trigger drawer', async () => {
    installTunnelServer({ live: true })
    const view = render(html`
      <${PatchbayWebhooksDrawer}
        open=${true}
        initialTab="webhooks"
        declarations=${[]}
        loading=${false}
        error=${null}
        selectedInstallationId=${null}
        onSelectInstallation=${vi.fn()}
        onClose=${vi.fn()}
        onRefreshAll=${vi.fn()}
      />
    `)
    await settle()

    expect(view.getByTestId('pb-wh-tunnel-strip').getAttribute('data-state')).toBe('running')
  })
})
