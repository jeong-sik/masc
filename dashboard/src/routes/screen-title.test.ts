import { act, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { observerHeaders } from '../../fixtures/observer/headers'
import { App } from '../app'
import { resetAuthStateForTests } from '../core/auth'
import { resetObserverStateForTests } from '../core/observer'
import { setUiLang } from '../lib/copy'
import { h } from '../lib/html'
import { resetShellStateForTests } from '../shell/shell-state'
import { ACCOUNT_SUBROUTES, navigate, OBSERVABILITY_SUBROUTES, resetRouterForTests, WORKSPACE_NAV } from './router'
import { ROUTE } from './paths'
import { SETTINGS_PAGES } from '../workspaces/settings/settings-catalog'

const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } })


const grouped = new Set(['observability', 'account'])
const SCREENS = [
  // A workspace with no entry below it is a screen of its own.
  ...WORKSPACE_NAV.filter((nav) => !grouped.has(nav.id)).flatMap((nav) => (nav.subtabs.length > 0 ? nav.subtabs.map((entry) => entry.path) : [nav.defaultPath])),
  ...[...OBSERVABILITY_SUBROUTES, ...ACCOUNT_SUBROUTES].map((entry) => entry.path),
  // The Keeper list opens a Keeper, whose name is the heading.
].filter((path) => path !== ROUTE.keepers)

describe('screen titles', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetShellStateForTests()
    resetRouterForTests(ROUTE.lanes)
    setUiLang('en')
    vi.spyOn(globalThis, 'fetch').mockImplementation(async (input) => {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url
      if (url === '/health') return json({ version: '0.89.0', account_mode: 'Multi_account', auth_methods: { google: true, github: false, local_operator: false } })
      if (url === '/auth/session') return json({ user_id: 'u-admin', csrf_token: 'csrf-1', expires_at_ms: Date.now() + 3_600_000 })
      if (url === '/api/v1/auth/whoami') return json({ principal: { kind: 'human', id: 'u-admin' }, role: 'admin' })
      if (url === '/api/v1/auth/events') return new Response(new ReadableStream<Uint8Array>(), { status: 200, headers: observerHeaders })
      return json({ error: 'not answered in this test' }, 500)
    })
  })

  afterEach(() => {
    setUiLang(null)
    vi.restoreAllMocks()
  })

  it('puts the menu name on the heading and the browser tab of every screen, though no read answers', async () => {
    const { container } = render(h(App, {}))
    for (const path of SCREENS) {
      act(() => navigate(path))
      await waitFor(() => {
        const headings = [...container.querySelectorAll('h1')].map((node) => node.textContent!.replace(/\s*\([^)]*\)$/, '').trim())
        expect([path, headings]).toEqual([path, [document.title.replace(/ · MASC$/, '')]])
      }, { timeout: 15_000 })
    }
  }, 120_000)

  it('puts the name of a settings page on its heading and the browser tab', async () => {
    const { container } = render(h(App, {}))
    for (const { id, title } of SETTINGS_PAGES) {
      act(() => navigate(`${ROUTE.settings}?section=${id}`))
      await waitFor(() => {
        const heading = container.querySelector('[data-testid="settings-workspace"] :is(h1, h2)[tabindex="-1"]')?.textContent?.trim()
        expect([id, heading, document.title]).toEqual([id, title.en, `${title.en} · MASC`])
      }, { timeout: 15_000 })
    }
  }, 60_000)
})
