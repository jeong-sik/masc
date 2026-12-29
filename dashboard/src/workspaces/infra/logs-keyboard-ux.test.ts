import { html } from '../../lib/html'
import { act, fireEvent, render } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  authSession,
  releaseAllViewStreams,
  resetAuthStateForTests,
  resetObserverStateForTests,
  resourceCache,
} from '../../core'
import { observedValue } from '../../core/resource-cache'
import { resetPortraitCacheForTests } from '../../lib/portrait-cache'
import { VirtualList, type VirtualListHandle } from '../../components/primitives/virtual-list'
import { resetRouterForTests } from '../../routes/router'
import { resetShellStateForTests } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { isLogsReadGqlUrl, logsReadFromLegacy } from '../../test-support/logs-read-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import { KeeperRoster } from '../keepers/keeper-roster'
import type { KeeperRosterItem } from '../keepers/types'
import { InfraWorkspace } from './index'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

function makeKeeper(name: string): KeeperRosterItem {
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
  }
}

describe('Logs & KeeperRoster VirtualList keyboard UX', () => {
  let container: HTMLDivElement
  let originalFetch: typeof globalThis.fetch

  beforeEach(() => {
    originalFetch = globalThis.fetch
    vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockImplementation(function (this: HTMLElement) {
      if (this.classList.contains('vlist')) return 460
      return 0
    })
    vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockImplementation(function (this: HTMLElement) {
      if (this.classList.contains('vlist')) return 960
      return 0
    })
    vi.spyOn(HTMLElement.prototype, 'scrollHeight', 'get').mockImplementation(function (this: HTMLElement) {
      if (this.classList.contains('vlist')) {
        return parseFloat((this.firstElementChild as HTMLElement | null)?.style.height ?? '') || 0
      }
      return 0
    })
    resetAuthStateForTests()
    resetPortraitCacheForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
    resetObserverStateForTests()
    resetShellStateForTests()
    resetRouterForTests()
    releaseAllViewStreams()
    resourceCache.clearAll()
    container = document.createElement('div')
    document.body.appendChild(container)
  })

  afterEach(() => {
    render(null, { container })
    container.remove()
    releaseAllViewStreams()
    resourceCache.clearAll()
    resetPortraitCacheForTests()
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
  })

  it('localizes Logs headers, scrolls .vlist on j/k/Home/End, guards dialogs/tablist, and handles 2-step Escape on search', async () => {
    const entries = Array.from({ length: 120 }, (_, i) => ({
      seq: 1000 - i,
      ts: new Date(1_700_000_000_000 - i * 1000).toISOString(),
      level: 'INFO',
      source: 'structured',
      module: `mod_${i}`,
      keeper_name: 'sangsu',
      message: `Log line #${i}`,
      details: { idx: i },
    }))
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (isLogsReadGqlUrl(String(input))) return jsonResponse(logsReadFromLegacy({ entries }))
      return jsonResponse({})
    }) as typeof fetch

    const onInspect = vi.fn()
    render(
      html`<${RoutedScreen} screen=${InfraWorkspace} subroute="logs" onNavigate=${vi.fn()} onInspect=${onInspect} />`,
      { container },
    )
    await vi.waitFor(() => expect(container.querySelectorAll('.v2-logs-row').length).toBeGreaterThan(0))
    // Flush passive effects scheduled by the snapshot render before dispatching keys.
    await act(async () => {})

    const headers = [...container.querySelectorAll('.v2-logs-table-header span')].map((el) => el.textContent?.trim())
    expect(headers).toEqual(['시각', '종류', '레벨', '모듈', '메시지'])

    const vlist = container.querySelector<HTMLElement>('.v2-logs-panel .vlist')!
    expect(vlist.scrollTop).toBe(0)

    await act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'j', code: 'KeyJ', bubbles: true, cancelable: true }))
    })
    await act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'j', code: 'KeyJ', bubbles: true, cancelable: true }))
    })
    const rowsAfterJ = [...container.querySelectorAll<HTMLElement>('.v2-logs-row')]
    expect(rowsAfterJ[1]?.style.background).toContain('var(--bg-4)')

    await act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'End', code: 'End', bubbles: true, cancelable: true }))
    })
    expect(vlist.scrollTop).toBe(120 * 34 - 460)

    await act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Home', code: 'Home', bubbles: true, cancelable: true }))
    })
    expect(vlist.scrollTop).toBe(0)

    await act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'j', code: 'KeyJ', bubbles: true, cancelable: true }))
    })
    const tablist = container.querySelector<HTMLElement>('[role="tablist"]')!
    await act(() => {
      tablist.dispatchEvent(new KeyboardEvent('keydown', { key: 'End', code: 'End', bubbles: true, cancelable: true }))
    })
    expect(vlist.scrollTop).toBe(0)

    const radios = document.createElement('div')
    radios.setAttribute('role', 'radiogroup')
    container.appendChild(radios)
    await act(() => {
      radios.dispatchEvent(new KeyboardEvent('keydown', { key: 'End', code: 'End', bubbles: true, cancelable: true }))
    })
    expect(vlist.scrollTop).toBe(0)
    radios.remove()

    const nativeDialog = document.createElement('dialog')
    nativeDialog.setAttribute('open', '')
    document.body.appendChild(nativeDialog)
    try {
      await act(() => {
        window.dispatchEvent(new KeyboardEvent('keydown', { key: 'End', code: 'End', bubbles: true, cancelable: true }))
      })
      expect(vlist.scrollTop).toBe(0)
    } finally {
      nativeDialog.remove()
    }

    const search = container.querySelector<HTMLInputElement>('input[aria-label="로그 검색"]')!
    expect(search.style.borderRadius).toBe('var(--field-radius, var(--radius-md))')
    search.focus()
    expect(document.activeElement).toBe(search)
    fireEvent.input(search, { target: { value: 'mod_5' } })
    expect(search.value).toBe('mod_5')

    // IME composing Escape must not clear the query or blur.
    fireEvent.keyDown(search, { key: 'Escape', isComposing: true })
    expect(search.value).toBe('mod_5')
    expect(document.activeElement).toBe(search)

    // First committed Escape clears query and keeps focus.
    fireEvent.keyDown(search, { key: 'Escape' })
    expect(search.value).toBe('')
    expect(document.activeElement).toBe(search)

    // Second committed Escape blurs.
    fireEvent.keyDown(search, { key: 'Escape' })
    expect(document.activeElement).not.toBe(search)
  })

  it('scrolls KeeperRoster VirtualList on j/k/End/Home navigation without losing selection', async () => {
    const keepers = Array.from({ length: 40 }, (_, i) => makeKeeper(`keeper-${String(i).padStart(2, '0')}`))
    let selected: string | null = keepers[0]!.name
    const onSelectKeeper = vi.fn((name: string) => { selected = name })

    const view = render(html`<${KeeperRoster}
      roster=${observedValue(keepers, Date.now())}
      turnsObservation=${null}
      selectedKeeper=${selected}
      onSelectKeeper=${onSelectKeeper}
      onCreatedKeeper=${vi.fn()}
    />`, { container })

    const rerenderWithSelection = () => {
      view.rerender(html`<${KeeperRoster}
        roster=${observedValue(keepers, Date.now())}
        turnsObservation=${null}
        selectedKeeper=${selected}
        onSelectKeeper=${onSelectKeeper}
        onCreatedKeeper=${vi.fn()}
      />`)
    }

    const vlist = container.querySelector<HTMLElement>('.kp-roster-list.vlist')!
    expect(vlist.scrollTop).toBe(0)

    await act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'j', code: 'KeyJ', bubbles: true, cancelable: true }))
    })
    expect(onSelectKeeper).toHaveBeenLastCalledWith('keeper-01')
    expect(document.activeElement?.getAttribute('data-keeper')).toBe('keeper-01')
    rerenderWithSelection()

    await act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'End', code: 'End', bubbles: true, cancelable: true }))
    })
    expect(onSelectKeeper).toHaveBeenLastCalledWith('keeper-39')
    expect(vlist.scrollTop).toBe(vlist.scrollHeight - vlist.clientHeight)
    expect(document.activeElement?.getAttribute('data-keeper')).toBe('keeper-39')
    rerenderWithSelection()

    await act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'k', code: 'KeyK', bubbles: true, cancelable: true }))
    })
    expect(onSelectKeeper).toHaveBeenLastCalledWith('keeper-38')
    rerenderWithSelection()

    await act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Home', code: 'Home', bubbles: true, cancelable: true }))
    })
    expect(onSelectKeeper).toHaveBeenLastCalledWith('keeper-00')
    expect(vlist.scrollTop).toBe(0)
    expect(document.activeElement?.getAttribute('data-keeper')).toBe('keeper-00')
  })

  it('syncs KeeperRoster selection on roving focus inside .vlist without hijacking focus from search input', async () => {
    const keepers = Array.from({ length: 12 }, (_, i) => makeKeeper(`keeper-${String(i).padStart(2, '0')}`))
    let selected: string | null = keepers[2]!.name
    const onSelectKeeper = vi.fn((name: string) => { selected = name })

    const view = render(html`<${KeeperRoster}
      roster=${observedValue(keepers, Date.now())}
      turnsObservation=${null}
      selectedKeeper=${selected}
      onSelectKeeper=${onSelectKeeper}
      onCreatedKeeper=${vi.fn()}
    />`, { container })

    const rerenderWithSelection = () => {
      view.rerender(html`<${KeeperRoster}
        roster=${observedValue(keepers, Date.now())}
        turnsObservation=${null}
        selectedKeeper=${selected}
        onSelectKeeper=${onSelectKeeper}
        onCreatedKeeper=${vi.fn()}
      />`)
    }

    const search = container.querySelector<HTMLInputElement>('input[data-shortcut-search="true"]')!
    const row0 = container.querySelector<HTMLButtonElement>('.kp-roster-row[data-keeper="keeper-00"]')!
    search.focus()
    fireEvent.focus(row0, { relatedTarget: search })
    expect(onSelectKeeper).not.toHaveBeenCalled()
    expect(selected).toBe('keeper-02')

    await act(() => {
      row0.focus()
    })
    expect(document.activeElement).toBe(row0)
    expect(onSelectKeeper).not.toHaveBeenCalled()

    await act(() => {
      fireEvent.keyDown(row0, { key: 'ArrowDown', code: 'ArrowDown', bubbles: true, cancelable: true })
    })
    expect(document.activeElement?.getAttribute('data-keeper')).toBe('keeper-01')
    expect(onSelectKeeper).toHaveBeenLastCalledWith('keeper-01')
    rerenderWithSelection()

    const row1 = document.activeElement as HTMLButtonElement
    await act(() => {
      fireEvent.keyDown(row1, { key: 'j', code: 'KeyJ', bubbles: true, cancelable: true })
    })
    expect(document.activeElement?.getAttribute('data-keeper')).toBe('keeper-02')
    expect(onSelectKeeper).toHaveBeenLastCalledWith('keeper-02')
    rerenderWithSelection()

    const row2 = document.activeElement as HTMLButtonElement
    await act(() => {
      fireEvent.keyDown(row2, { key: 'ArrowUp', code: 'ArrowUp', bubbles: true, cancelable: true })
    })
    expect(document.activeElement?.getAttribute('data-keeper')).toBe('keeper-01')
    expect(onSelectKeeper).toHaveBeenLastCalledWith('keeper-01')
  })

  it('exposes scrollToIndex on VirtualListHandle without DOM transform parsing', async () => {
    const items = Array.from({ length: 40 }, (_, i) => ({ id: `row-${i}`, label: `Row ${i}` }))
    const navRef: { current: VirtualListHandle | null } = { current: null }
    const { container } = render(html`
      <${VirtualList}
        items=${items}
        estimateSize=${50}
        height=${400}
        navRef=${navRef}
        getItemKey=${(item: { readonly id: string }) => item.id}
        renderItem=${(item: { readonly label: string }) => html`<div>${item.label}</div>`}
      />
    `)
    const vlist = container.querySelector('.vlist') as HTMLElement
    expect(navRef.current).not.toBeNull()
    expect(vlist.scrollTop).toBe(0)

    await act(() => {
      navRef.current?.scrollToIndex(20)
    })
    expect(vlist.scrollTop).toBeGreaterThan(0)

    await act(() => {
      navRef.current?.scrollToIndex(0)
    })
    expect(vlist.scrollTop).toBe(0)
  })

  it('toggles long-message wrap and inspects on unmodified Enter/Space without firing on held repeat or Alt+Enter', async () => {
    const longMsg = 'L'.repeat(100)
    const entries = [{
      seq: 1,
      ts: new Date(1_700_000_000_000).toISOString(),
      level: 'INFO',
      source: 'structured',
      module: 'mod_long',
      keeper_name: 'sangsu',
      message: longMsg,
      details: { idx: 0 },
    }]
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      if (isLogsReadGqlUrl(String(input))) return jsonResponse(logsReadFromLegacy({ entries }))
      return jsonResponse({})
    }) as typeof fetch

    const onInspect = vi.fn()
    render(
      html`<${RoutedScreen} screen=${InfraWorkspace} subroute="logs" onNavigate=${vi.fn()} onInspect=${onInspect} />`,
      { container },
    )
    await vi.waitFor(() => expect(container.querySelector('.v2-logs-row')).not.toBeNull())
    await act(async () => {})

    const row = container.querySelector<HTMLElement>('.v2-logs-row')!
    expect(row.classList.contains('v2-logs-row--wrap')).toBe(false)

    expect(fireEvent.keyDown(row, { key: 'Enter', altKey: true })).toBe(true)
    expect(onInspect).not.toHaveBeenCalled()
    expect(row.classList.contains('v2-logs-row--wrap')).toBe(false)

    expect(fireEvent.keyDown(row, { key: ' ', repeat: true })).toBe(false)
    expect(onInspect).not.toHaveBeenCalled()
    expect(row.classList.contains('v2-logs-row--wrap')).toBe(false)

    expect(fireEvent.keyDown(row, { key: 'Enter' })).toBe(false)
    expect(onInspect).toHaveBeenCalledTimes(1)
    expect(container.querySelector('.v2-logs-row')?.classList.contains('v2-logs-row--wrap')).toBe(true)

    expect(fireEvent.keyDown(container.querySelector('.v2-logs-row')!, { key: ' ' })).toBe(false)
    expect(onInspect).toHaveBeenCalledTimes(2)
    expect(container.querySelector('.v2-logs-row')?.classList.contains('v2-logs-row--wrap')).toBe(false)
  })
})
