// @vitest-environment jsdom

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, waitFor } from '@testing-library/react'
import { html } from '../../lib/html'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetObserverStateForTests } from '../../core/observer'
import { observedValue, resourceCache } from '../../core/resource-cache'
import { resetPortraitCacheForTests } from '../../lib/portrait-cache'
import { resetRouterForTests } from '../../routes/router'
import { resetShellStateForTests, viewportWidth } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  KEEPER_MEMORY_FACTS_GQL_OP,
  KEEPER_MEMORY_INTERNALS_GQL_OP,
  KEEPER_MEMORY_JOURNAL_GQL_OP,
  keeperMemoryFactsFromLegacy,
  keeperMemoryJournalFromLegacy,
} from '../../test-support/keeper-memory-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { focusCurrentSearchInput } from '../../app'
import { KeeperMemoryTab } from './keeper-memory-tab'
import { KeeperRoster } from './keeper-roster'
import { PersonalKeepersWorkspace } from './personal-keepers-workspace'
import type { KeeperRosterItem } from './types'

function makeRosterItem(name: string, more: Partial<KeeperRosterItem> = {}): KeeperRosterItem {
  return {
    name,
    ownership: { kind: 'operator' },
    status: 'running',
    phase: 'running',
    health: 'healthy',
    paused: false,
    keepalive_running: true,
    activation_mode: 'autonomous',
    runtime_id: 'rt-1',
    sandbox_profile: 'microvm',
    group: 'co',
    context_ratio: 0.4,
    context_tokens: 1,
    context_max: 2,
    context_unavailable_reason: null,
    attention: { state: 'clear' },
    runtime_blocker_summary: null,
    last_failure: null,
    directory_issue: null,
    turns_24h: 3,
    candle_balance_milli: '0',
    portrait_equipment: null,
    chat_control_token: null,
    active_turn: null,
    ...more,
  }
}

const jsonResponse = (body: unknown): Response =>
  new Response(JSON.stringify(body), {
    status: 200,
    headers: { 'Content-Type': 'application/json' },
  })

describe('Keepers search & keyboard UX', () => {
  const originalWidth = viewportWidth.peek()

  beforeEach(() => {
    viewportWidth.value = 1280
    authSession.value = makeSignedInSession({ role: 'admin', accountId: 'acct-admin' })
    resetObserverStateForTests()
    resetPortraitCacheForTests()
    resetRouterForTests('/keepers')
    resetShellStateForTests()
    resourceCache.clearAll()
    vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockReturnValue(480)
    vi.spyOn(HTMLElement.prototype, 'offsetHeight', 'get').mockReturnValue(480)
    vi.spyOn(HTMLElement.prototype, 'offsetWidth', 'get').mockReturnValue(260)
  })

  afterEach(() => {
    cleanup()
    resourceCache.clearAll()
    resetAuthStateForTests()
    resetObserverStateForTests()
    resetPortraitCacheForTests()
    resetRouterForTests()
    resetShellStateForTests()
    viewportWidth.value = originalWidth
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
  })

  describe('KeeperRoster', () => {
    const items = [
      makeRosterItem('alpha-one', { group: 'team-a', runtime_id: 'rt-alpha' }),
      makeRosterItem('beta-two', { group: 'team-b', runtime_id: 'rt-beta' }),
      makeRosterItem('gamma-three', { group: 'team-c', runtime_id: 'rt-gamma' }),
    ]

    it('focuses search on `/`, shows match count, and handles Escape clear-then-blur', () => {
      const view = render(html`<${KeeperRoster}
        roster=${observedValue(items, Date.now())}
        turnsObservation=${null}
        selectedKeeper="alpha-one"
        onSelectKeeper=${vi.fn()}
        onCreatedKeeper=${vi.fn()}
      />`)

      const search = view.getByRole('searchbox', { name: 'Keeper 검색' }) as HTMLInputElement
      expect(search.getAttribute('data-shortcut-search')).toBe('true')
      expect(view.queryByTestId('keeper-roster-match-count')).toBeNull()

      fireEvent.keyDown(document.body, { key: '/' })
      expect(document.activeElement).toBe(search)

      fireEvent.input(search, { target: { value: 'beta' } })
      expect(view.getByTestId('keeper-roster-match-count').textContent?.trim()).toBe('1 / 3')

      // First Escape clears query without blurring.
      fireEvent.keyDown(search, { key: 'Escape' })
      expect(search.value).toBe('')
      expect(view.queryByTestId('keeper-roster-match-count')).toBeNull()
      expect(document.activeElement).toBe(search)

      // Second Escape blurs empty search input.
      fireEvent.keyDown(search, { key: 'Escape' })
      expect(document.activeElement).not.toBe(search)
    })

    it('opens the first hit of a search with Enter, and goes into the hits with ArrowDown', async () => {
      const onSelectKeeper = vi.fn()
      const view = render(html`<${KeeperRoster}
        roster=${observedValue(items, Date.now())}
        turnsObservation=${null}
        selectedKeeper="alpha-one"
        onSelectKeeper=${onSelectKeeper}
        onCreatedKeeper=${vi.fn()}
      />`)
      const search = view.getByRole('searchbox', { name: 'Keeper 검색' })
      const press = (key: string, more: KeyboardEventInit = {}) => {
        search.focus()
        fireEvent.keyDown(search, { key, ...more })
      }

      press('Enter')
      fireEvent.input(search, { target: { value: 'gamma' } })
      press('Enter', { isComposing: true })
      press('ArrowDown')
      await waitFor(() => expect(document.activeElement?.getAttribute('data-keeper')).toBe('gamma-three'))
      expect(onSelectKeeper).not.toHaveBeenCalled()

      press('Enter')
      expect(onSelectKeeper.mock.calls).toEqual([['gamma-three']])
      expect(document.activeElement).toBe(document.body)

      fireEvent.input(search, { target: { value: 'nobody' } })
      press('Enter')
      expect(onSelectKeeper).toHaveBeenCalledOnce()
    })

    it('navigates with IME-safe KeyJ ("ㅓ"), KeyK, ArrowDown/ArrowUp outside .vlist, Home, and End while ignoring composing/modals/mobile-detail', () => {
      const onSelectKeeper = vi.fn()
      const renderRoster = (selectedKeeper: string | null) => html`<${KeeperRoster}
        roster=${observedValue(items, Date.now())}
        turnsObservation=${null}
        selectedKeeper=${selectedKeeper}
        onSelectKeeper=${onSelectKeeper}
        onCreatedKeeper=${vi.fn()}
      />`

      const view = render(renderRoster('alpha-one'))

      // Korean 2-beolsik IME sends key='ㅓ' with code='KeyJ'.
      fireEvent.keyDown(document.body, { code: 'KeyJ', key: 'ㅓ' })
      expect(onSelectKeeper).toHaveBeenLastCalledWith('beta-two')

      view.rerender(renderRoster('beta-two'))
      fireEvent.keyDown(document.body, { code: 'KeyK', key: 'ㅏ' })
      expect(onSelectKeeper).toHaveBeenLastCalledWith('alpha-one')

      fireEvent.keyDown(document.body, { key: 'End' })
      expect(onSelectKeeper).toHaveBeenLastCalledWith('gamma-three')

      view.rerender(renderRoster('gamma-three'))
      fireEvent.keyDown(document.body, { key: 'Home' })
      expect(onSelectKeeper).toHaveBeenLastCalledWith('alpha-one')

      view.rerender(renderRoster('alpha-one'))
      fireEvent.keyDown(document.body, { key: 'ArrowDown' })
      expect(onSelectKeeper).toHaveBeenLastCalledWith('beta-two')

      // IME composing keydowns are ignored.
      onSelectKeeper.mockClear()
      fireEvent.keyDown(document.body, { code: 'KeyJ', key: 'ㅓ', isComposing: true })
      expect(onSelectKeeper).not.toHaveBeenCalled()

      // Editable target is ignored.
      const search = view.getByRole('searchbox', { name: 'Keeper 검색' })
      fireEvent.keyDown(search, { code: 'KeyJ', key: 'j' })
      expect(onSelectKeeper).not.toHaveBeenCalled()

      // Open modal dialog blocks navigation.
      const modal = document.createElement('div')
      modal.setAttribute('role', 'dialog')
      modal.setAttribute('aria-modal', 'true')
      document.body.appendChild(modal)
      try {
        fireEvent.keyDown(document.body, { code: 'KeyJ', key: 'j' })
        expect(onSelectKeeper).not.toHaveBeenCalled()
      } finally {
        modal.remove()
      }

      // Mobile detail pane blocks roster navigation.
      view.unmount()
      viewportWidth.value = 390
      const detail = render(html`
        <div data-keeper-pane="detail">
          <${KeeperRoster}
            roster=${observedValue(items, Date.now())}
            turnsObservation=${null}
            selectedKeeper="alpha-one"
            onSelectKeeper=${onSelectKeeper}
            onCreatedKeeper=${vi.fn()}
          />
        </div>
      `)
      fireEvent.keyDown(detail.container, { code: 'KeyJ', key: 'j' })
      expect(onSelectKeeper).not.toHaveBeenCalled()
    })
  })

  describe('PersonalKeepersWorkspace', () => {
    const personalRows = [
      { keeperId: 'pk-alpha', engineName: 'kp-alpha', runtimeId: 'rt-1', readers: 'OWNER_ONLY' },
      { keeperId: 'pk-beta', engineName: 'kp-beta', runtimeId: 'rt-2', readers: 'OWNER_ONLY' },
      { keeperId: 'pk-gamma', engineName: 'kp-gamma', runtimeId: 'rt-3', readers: 'SHARED_POOL' },
    ]

    function stubPersonalFetch() {
      vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
        const url = new URL(typeof input === 'string' ? input : input instanceof URL ? input.href : input.url, 'http://localhost')
        const op = url.pathname === '/graphql' ? url.searchParams.get('operationName') : null
        if (op === 'PersonalKeepersWireListQuery') {
          return jsonResponse({ data: { personalKeepers: personalRows } })
        }
        if (op === 'PersonalKeepersWireProviderAccountsQuery') {
          return jsonResponse({
            data: {
              providerAccounts: {
                accounts: [],
                runtimes: [],
              },
            },
          })
        }
        return jsonResponse({ data: { integrations: [] } })
      }))
    }

    it('focuses search on `/`, shows match count, clears-then-blurs on Escape, and navigates with KeyJ/KeyK/Home/End', async () => {
      stubPersonalFetch()
      const session = makeSignedInSession({ role: 'worker', accountId: 'acct-worker' })
      authSession.value = session
      const onNavigate = vi.fn()
      const scrollIntoView = vi.fn()
      HTMLElement.prototype.scrollIntoView = scrollIntoView

      const view = render(html`<${PersonalKeepersWorkspace}
        session=${session}
        subroute=""
        entityId="pk-alpha"
        entityTab="config"
        onNavigate=${onNavigate}
        onInspect=${vi.fn()}
      />`)

      await view.findByRole('button', { name: /pk-beta/ })
      const search = view.getByRole('searchbox', { name: '개인 Keeper 검색' }) as HTMLInputElement
      expect(search.getAttribute('data-shortcut-search')).toBe('true')
      expect(view.queryByTestId('personal-keeper-match-count')).toBeNull()

      fireEvent.keyDown(document.body, { key: '/' })
      expect(document.activeElement).toBe(search)

      fireEvent.input(search, { target: { value: 'gamma' } })
      expect(view.getByTestId('personal-keeper-match-count').textContent?.trim()).toBe('1 / 3')

      fireEvent.keyDown(search, { key: 'Escape' })
      expect(search.value).toBe('')
      expect(view.queryByTestId('personal-keeper-match-count')).toBeNull()
      expect(document.activeElement).toBe(search)

      fireEvent.keyDown(search, { key: 'Escape' })
      expect(document.activeElement).not.toBe(search)

      // IME-safe navigation + Home/End.
      fireEvent.keyDown(document.body, { code: 'KeyJ', key: 'ㅓ' })
      expect(onNavigate).toHaveBeenLastCalledWith('/keepers/pk-beta/config?scope=personal')
      expect(scrollIntoView).toHaveBeenCalledWith({ block: 'nearest' })

      view.rerender(html`<${PersonalKeepersWorkspace}
        session=${session}
        subroute=""
        entityId="pk-beta"
        entityTab="config"
        onNavigate=${onNavigate}
        onInspect=${vi.fn()}
      />`)
      fireEvent.keyDown(document.body, { code: 'KeyK', key: 'ㅏ' })
      expect(onNavigate).toHaveBeenLastCalledWith('/keepers/pk-alpha/config?scope=personal')

      fireEvent.keyDown(document.body, { key: 'End' })
      expect(onNavigate).toHaveBeenLastCalledWith('/keepers/pk-gamma/config?scope=personal')

      view.rerender(html`<${PersonalKeepersWorkspace}
        session=${session}
        subroute=""
        entityId="pk-gamma"
        entityTab="config"
        onNavigate=${onNavigate}
        onInspect=${vi.fn()}
      />`)
      fireEvent.keyDown(document.body, { key: 'Home' })
      expect(onNavigate).toHaveBeenLastCalledWith('/keepers/pk-alpha/config?scope=personal')

      // IME composition is ignored.
      onNavigate.mockClear()
      fireEvent.keyDown(document.body, { code: 'KeyJ', key: 'ㅓ', isComposing: true })
      expect(onNavigate).not.toHaveBeenCalled()
    })
  })

  describe('KeeperMemoryTab', () => {
    function stubMemoryFetch() {
      vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
        const url = new URL(typeof input === 'string' ? input : input instanceof URL ? input.href : input.url, 'http://localhost')
        const op = url.pathname.endsWith('/graphql') ? url.searchParams.get('operationName') : null
        if (op === KEEPER_MEMORY_FACTS_GQL_OP) {
          return jsonResponse(keeperMemoryFactsFromLegacy({
            ordinary: {
              present: true,
              facts: [{
                memory_id: 'sha256:' + 'a'.repeat(64),
                claim: 'Memory search claim',
                category: 'lesson',
                last_seen: 1720000000,
              }],
            },
            source_bound: { present: false },
          }, 'test'))
        }
        if (op === KEEPER_MEMORY_JOURNAL_GQL_OP) {
          return jsonResponse(keeperMemoryJournalFromLegacy({ returned: 0, entries: [], activity: { events: [] } }, 'test'))
        }
        if (op === KEEPER_MEMORY_INTERNALS_GQL_OP) {
          return jsonResponse({ data: { keeperMemoryOsInternals: null } })
        }
        if (url.pathname.endsWith('/prompt-captures')) {
          return jsonResponse({ schema: 'masc.prompt-capture-index.v1', keeper: 'test', count: 0, skipped_rows: 0, entries: [] })
        }
        return jsonResponse({})
      }))
    }

    it('focuses search on `/` and handles Escape clear-then-blur in both reading and Dive modes', async () => {
      stubMemoryFetch()
      const view = render(html`<${RoutedScreen}
        screen=${KeeperMemoryTab}
        keeperName="test"
        ownership=${{ kind: 'operator' }}
      />`)

      const search = view.getByRole('searchbox', { name: '기억 찾기' }) as HTMLInputElement
      expect(search.getAttribute('data-shortcut-search')).toBe('true')

      // Reading mode: `/` focuses, Escape clears then blurs.
      fireEvent.keyDown(document.body, { key: '/' })
      expect(document.activeElement).toBe(search)

      fireEvent.input(search, { target: { value: 'reading-term' } })
      expect(search.value).toBe('reading-term')

      fireEvent.keyDown(search, { key: 'Escape' })
      expect(search.value).toBe('')
      expect(document.activeElement).toBe(search)

      fireEvent.keyDown(search, { key: 'Escape' })
      expect(document.activeElement).not.toBe(search)

      // Switch to Dive mode.
      fireEvent.click(view.getByRole('button', { name: '자세히 보기' }))
      await waitFor(() => expect(view.getByRole('button', { name: '기억 읽기로' })).toBeTruthy())

      fireEvent.keyDown(document.body, { key: '/' })
      expect(document.activeElement).toBe(search)

      fireEvent.input(search, { target: { value: 'dive-term' } })
      expect(search.value).toBe('dive-term')

      fireEvent.keyDown(search, { key: 'Escape' })
      expect(search.value).toBe('')
      expect(document.activeElement).toBe(search)

      fireEvent.keyDown(search, { key: 'Escape' })
      expect(document.activeElement).not.toBe(search)
    })

    it('skips a collapsed roster in focusCurrentSearchInput() and `/` handling, focusing .kp-mem-search and blocking KeyJ/KeyK', () => {
      stubMemoryFetch()
      const onSelectKeeper = vi.fn()
      const items = [
        makeRosterItem('alpha-one', { group: 'team-a', runtime_id: 'rt-alpha' }),
        makeRosterItem('beta-two', { group: 'team-b', runtime_id: 'rt-beta' }),
      ]
      const view = render(html`
        <main id="main-content">
          <div className="kp-root" data-roster-collapsed="true">
            <${KeeperRoster}
              roster=${observedValue(items, Date.now())}
              turnsObservation=${null}
              selectedKeeper="alpha-one"
              onSelectKeeper=${onSelectKeeper}
              onCreatedKeeper=${vi.fn()}
              collapsed=${true}
            />
            <${RoutedScreen}
              screen=${KeeperMemoryTab}
              keeperName="test"
              ownership=${{ kind: 'operator' }}
            />
          </div>
        </main>
      `)

      const rosterAside = view.container.querySelector('.kp-roster')
      expect(rosterAside?.getAttribute('aria-hidden')).toBe('true')
      const memSearch = view.container.querySelector<HTMLInputElement>('.kp-mem-search')!
      expect(memSearch).toBeTruthy()

      // App-level focusCurrentSearchInput() skips the collapsed roster input and lands on .kp-mem-search.
      expect(focusCurrentSearchInput()).toBe(true)
      expect(document.activeElement).toBe(memSearch)

      // Window `/` shortcut also focuses .kp-mem-search when blurred.
      memSearch.blur()
      expect(document.activeElement).not.toBe(memSearch)
      fireEvent.keyDown(document.body, { key: '/' })
      expect(document.activeElement).toBe(memSearch)

      // KeyJ/KeyK do not step the collapsed roster.
      memSearch.blur()
      fireEvent.keyDown(document.body, { code: 'KeyJ', key: 'j' })
      fireEvent.keyDown(document.body, { code: 'KeyK', key: 'k' })
      expect(onSelectKeeper).not.toHaveBeenCalled()
    })
  })
})
