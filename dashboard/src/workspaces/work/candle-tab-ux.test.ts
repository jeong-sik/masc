import { html } from '../../lib/html'
import { act, cleanup, fireEvent } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

vi.mock('uplot', () => {
  class MockUPlot {
    width = 480
    constructor(_opts: unknown, _data: unknown, mount?: HTMLElement) {
      if (mount) {
        const el = document.createElement('div')
        el.className = 'uplot-mock'
        mount.appendChild(el)
      }
    }
    setData(): void {}
    setSize(): void {}
    destroy(): void {}
    static sync(key: string) {
      return { key }
    }
  }
  return { default: MockUPlot }
})

import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { resourceCache } from '../../core/resource-cache'
import { resetPortraitCacheForTests } from '../../lib/portrait-cache'
import { keeperPath } from '../../routes/paths'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makeSignedInSession } from '../../test-support/auth-session'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import {
  gqlCandleLedgerReady,
  gqlGoalCandleObserved,
  isCandleTabLedgerRead,
  isGoalCandleObservationRead,
} from '../../test-support/candle-graphql'
import { renderInShell as render } from '../../test-support/relay-shell'
import { isWorkspacePathsRead, workspacePathsReply } from '../../test-support/workspace-paths-graphql'
import { CandleTab } from './candle-tab'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  })
}

async function flushUi(rounds = 4): Promise<void> {
  for (let i = 0; i < rounds; i++) {
    await act(async () => {
      await Promise.resolve()
    })
  }
}

const SAMPLE_BALANCES = [
  {
    keeper: 'sangsu',
    balanceMilli: '50000',
    decayedMilli: '42501',
    lastEventUnix: 1732430000,
    ownedItems: ['crown', 'cape'],
    equipped: { face: null, neck: null, head: 'crown', hand: null, base: null, back: 'cape' },
  },
  {
    keeper: 'alpha',
    balanceMilli: '20000',
    decayedMilli: '18000',
    lastEventUnix: 1732420000,
    ownedItems: ['lantern'],
    equipped: { face: null, neck: null, head: null, hand: 'lantern', base: null, back: null },
  },
  {
    keeper: 'beta',
    balanceMilli: '10000',
    decayedMilli: '9000',
    lastEventUnix: 1732410000,
    ownedItems: [],
    equipped: { face: null, neck: null, head: null, hand: null, base: null, back: null },
  },
]

function mountCandleTab(opts: {
  readonly ledgerOverrides?: Record<string, unknown>
  readonly onNavigate?: (path: string) => void
  readonly onGoalInspect?: (goalId: string) => void
  readonly entityId?: string
} = {}) {
  const onNavigate = opts.onNavigate ?? vi.fn()
  const onInspect = vi.fn()
  const goalInspectCalls: string[] = []
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    if (url.includes('/portrait.png')) {
      return new Response(new Blob(['png'], { type: 'image/png' }), {
        status: 200,
        headers: { 'Content-Type': 'image/png' },
      })
    }
    if (isCandleTabLedgerRead(input, init)) {
      return jsonResponse({ data: gqlCandleLedgerReady(opts.ledgerOverrides ?? {}) })
    }
    if (isWorkspacePathsRead(input, init)) return workspacePathsReply('/work')
    if (isGoalCandleObservationRead(input, init)) {
      const parsed = parseGraphqlRequest(input, init)
      const goalId = String(parsed?.vars.goalId ?? '')
      goalInspectCalls.push(goalId)
      opts.onGoalInspect?.(goalId)
      return jsonResponse({ data: gqlGoalCandleObserved({ goalId }) })
    }
    return jsonResponse({})
  }) as typeof fetch

  const container = document.createElement('div')
  document.body.appendChild(container)
  const view = render(
    html`<${CandleTab} onNavigate=${onNavigate} onInspect=${onInspect} entityId=${opts.entityId} />`,
    { container },
  )
  return { container, unmount: view.unmount, onNavigate, goalInspectCalls }
}

describe('CandleTab UX & keyboard navigation', () => {
  beforeEach(() => {
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()
    resetPortraitCacheForTests()
    resetShellStateForTests()
    resetAuthStateForTests()
    authSession.value = makeSignedInSession({ role: 'admin' })
    vi.spyOn(URL, 'createObjectURL').mockReturnValue('blob:candle-ux-portrait')
    vi.spyOn(URL, 'revokeObjectURL').mockImplementation(() => {})
  })

  afterEach(() => {
    cleanup()
    document.body.innerHTML = ''
    vi.restoreAllMocks()
  })

  it('shows the ledger it last read when it is opened again', async () => {
    const first = mountCandleTab({ ledgerOverrides: { balances: SAMPLE_BALANCES } })
    await flushUi()
    expect(first.container.textContent).toContain('Keeper Candle 리더보드 (3)')
    first.unmount()

    resourceCache.invalidateAll()
    const again = mountCandleTab({ ledgerOverrides: { balances: SAMPLE_BALANCES.slice(0, 1) } })
    expect(again.container.textContent).toContain('Keeper Candle 리더보드 (3)')
    await flushUi()
    expect(again.container.textContent).toContain('Keeper Candle 리더보드 (1)')
  })

  it('de-noises zero-count diagnostic badges to idle and highlights positive counts', async () => {
    const zeroMount = mountCandleTab({
      ledgerOverrides: {
        diagnostics: {
          unattributedCount: 0,
          backlogFencedCount: 0,
          zeroLinkedTasksGoals: 0,
          heldWindowsCount: 0,
          items: [],
        },
      },
    })
    await flushUi()

    const zeroBadges = [...zeroMount.container.querySelectorAll('[data-testid="candle-diagnostics-disclosure"] .wk-chips .wk-badge')]
    expect(zeroBadges.map((b) => b.textContent?.trim())).toEqual([
      '보류 창: 0',
      '미귀속: 0',
      '백로그 격리: 0',
      '무작업 Goal: 0',
    ])
    for (const badge of zeroBadges) {
      expect(badge.classList.contains('wk-badge--idle')).toBe(true)
      expect(badge.classList.contains('wk-badge--warn')).toBe(false)
      expect(badge.classList.contains('wk-badge--err')).toBe(false)
    }

    zeroMount.unmount()
    zeroMount.container.remove()
    resourceCache.clearAll()
    resetRelayEnvironmentForTest()

    const positiveMount = mountCandleTab({
      ledgerOverrides: {
        diagnostics: {
          unattributedCount: 2,
          backlogFencedCount: 3,
          zeroLinkedTasksGoals: 4,
          heldWindowsCount: 1,
          items: [],
        },
      },
    })
    await flushUi()

    const posBadges = [...positiveMount.container.querySelectorAll('[data-testid="candle-diagnostics-disclosure"] .wk-chips .wk-badge')]
    expect(posBadges.map((b) => b.textContent?.trim())).toEqual([
      '보류 창: 1',
      '미귀속: 2',
      '백로그 격리: 3',
      '무작업 Goal: 4',
    ])
    expect(posBadges[0]?.classList.contains('wk-badge--warn')).toBe(true)
    expect(posBadges[1]?.classList.contains('wk-badge--err')).toBe(true)
    expect(posBadges[2]?.classList.contains('wk-badge--warn')).toBe(true)
    expect(posBadges[3]?.classList.contains('wk-badge--idle')).toBe(true)
  })

  it('filters leaderboard by keeper name, owned item, and humanized Korean slot label, and clears on Escape', async () => {
    const { container } = mountCandleTab({ ledgerOverrides: { balances: SAMPLE_BALANCES } })
    await flushUi()

    const searchInput = container.querySelector<HTMLInputElement>('input[aria-label="Keeper 리더보드 검색"]')!
    expect(searchInput).not.toBeNull()
    expect(searchInput.getAttribute('data-shortcut-search')).toBe('true')

    const rowsText = () => [...container.querySelectorAll('[aria-label="Keeper Candle 리더보드"] tbody tr')].map((tr) => tr.textContent ?? '')

    // `/` focuses search input
    act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: '/', bubbles: true, cancelable: true }))
    })
    expect(document.activeElement).toBe(searchInput)

    // Filter by keeper name
    fireEvent.input(searchInput, { target: { value: 'alpha' } })
    await flushUi()
    expect(rowsText()).toHaveLength(1)
    expect(rowsText()[0]).toContain('alpha')
    expect(container.textContent).toContain('1 / 3')

    // Filter by owned item
    fireEvent.input(searchInput, { target: { value: 'crown' } })
    await flushUi()
    expect(rowsText()).toHaveLength(1)
    expect(rowsText()[0]).toContain('sangsu')

    // Filter by humanized Korean slot label (empty slots must not false-match)
    fireEvent.input(searchInput, { target: { value: '머리' } })
    await flushUi()
    expect(rowsText()).toHaveLength(1)
    expect(rowsText()[0]).toContain('sangsu')

    // Empty match message
    fireEvent.input(searchInput, { target: { value: 'no-such-keeper' } })
    await flushUi()
    expect(container.textContent).toContain('검색 조건에 맞는 Keeper가 없습니다.')
    expect(container.textContent).toContain('0 / 3')

    // Escape clears query and restores full list
    fireEvent.keyDown(searchInput, { key: 'Escape' })
    await flushUi()
    expect(searchInput.value).toBe('')
    expect(rowsText()).toHaveLength(3)
    expect(container.textContent).not.toContain('3 / 3')
  })

  it('supports j/k/ArrowDown/ArrowUp selection, Enter/click navigation, and ignores editable/IME keydowns', async () => {
    const onNavigate = vi.fn()
    const { container } = mountCandleTab({ ledgerOverrides: { balances: SAMPLE_BALANCES }, onNavigate })
    await flushUi()

    const rows = () => [...container.querySelectorAll<HTMLTableRowElement>('[aria-label="Keeper Candle 리더보드"] tbody tr')]
    const selectedIndex = () => rows().findIndex((tr) => tr.getAttribute('data-selected') === 'true')

    expect(selectedIndex()).toBe(-1)

    // First j selects row 0 (sangsu)
    act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'j', code: 'KeyJ', bubbles: true, cancelable: true }))
    })
    await flushUi()
    expect(selectedIndex()).toBe(0)

    // ArrowDown moves to row 1 (alpha)
    act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowDown', bubbles: true, cancelable: true }))
    })
    await flushUi()
    expect(selectedIndex()).toBe(1)

    // k moves back to row 0 (sangsu)
    act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'k', code: 'KeyK', bubbles: true, cancelable: true }))
    })
    await flushUi()
    expect(selectedIndex()).toBe(0)

    // ArrowDown twice moves to row 2 (beta)
    act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowDown', bubbles: true, cancelable: true }))
    })
    await flushUi()
    act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowDown', bubbles: true, cancelable: true }))
    })
    await flushUi()
    expect(selectedIndex()).toBe(2)

    // ArrowUp moves to row 1 (alpha)
    act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowUp', bubbles: true, cancelable: true }))
    })
    await flushUi()
    expect(selectedIndex()).toBe(1)

    // Editable input target ignores j/k
    const searchInput = container.querySelector<HTMLInputElement>('input[aria-label="Keeper 리더보드 검색"]')!
    fireEvent.keyDown(searchInput, { key: 'j', code: 'KeyJ' })
    await flushUi()
    expect(selectedIndex()).toBe(1)

    // IME composing ignores j/k
    act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'j', code: 'KeyJ', isComposing: true, bubbles: true, cancelable: true }))
    })
    await flushUi()
    expect(selectedIndex()).toBe(1)

    // Enter on window navigates to selected keeper's portrait-candle page
    act(() => {
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }))
    })
    await flushUi()
    expect(onNavigate).toHaveBeenLastCalledWith(keeperPath('alpha', 'portrait-candle'))

    // Row click navigates directly
    fireEvent.click(rows()[2]!)
    await flushUi()
    expect(onNavigate).toHaveBeenLastCalledWith(keeperPath('beta', 'portrait-candle'))
  })

  it('submits Goal Candle inspection on Enter and ignores IME composing Enter', async () => {
    const { container, goalInspectCalls } = mountCandleTab({
      ledgerOverrides: {
        diagnostics: {
          unattributedCount: 0,
          backlogFencedCount: 0,
          zeroLinkedTasksGoals: 0,
          heldWindowsCount: 1,
          items: [],
        },
      },
    })
    await flushUi()

    const goalInput = container.querySelector<HTMLInputElement>('input[aria-label="Goal Candle 조회 ID"]')!
    fireEvent.input(goalInput, { target: { value: 'goal-enter-1' } })
    await flushUi()

    // IME composing Enter must not trigger inspection
    fireEvent.keyDown(goalInput, { key: 'Enter', isComposing: true })
    await flushUi()
    expect(goalInspectCalls).toEqual([])

    // Legacy keyCode 229 composing Enter must not trigger inspection
    fireEvent.keyDown(goalInput, { key: 'Enter', keyCode: 229 })
    await flushUi()
    expect(goalInspectCalls).toEqual([])

    // Committed Enter triggers inspection
    fireEvent.keyDown(goalInput, { key: 'Enter' })
    await flushUi()
    expect(goalInspectCalls).toEqual(['goal-enter-1'])
  })

  it('follows visual DataTable sort order for j/k/ArrowDown/ArrowUp and Enter across ascending and descending sorts', async () => {
    const onNavigate = vi.fn()
    const { container } = mountCandleTab({ ledgerOverrides: { balances: SAMPLE_BALANCES }, onNavigate })
    await flushUi()

    const table = () => container.querySelector('[aria-label="Keeper Candle 리더보드"]')!
    const sortButton = (label: string) =>
      [...table().querySelectorAll<HTMLButtonElement>('thead th button.dtable-sort-btn')]
        .find((btn) => btn.textContent?.includes(label))!
    const headerAriaSort = (label: string) =>
      sortButton(label).closest('th')?.getAttribute('aria-sort')
    const rows = () => [...table().querySelectorAll<HTMLTableRowElement>('tbody tr')]
    const rowKeepers = () => rows().map((tr) => tr.querySelector('td')?.textContent?.match(/sangsu|alpha|beta/)?.[0] ?? '')
    const selectedIndex = () => rows().findIndex((tr) => tr.getAttribute('data-selected') === 'true')
    const pressWindowKey = async (key: string, code?: string) => {
      act(() => {
        window.dispatchEvent(new KeyboardEvent('keydown', { key, code, bubbles: true, cancelable: true }))
      })
      await flushUi()
    }

    const expectedOrderFor = (column: 'decayed' | 'keeper', ariaSort: string | null | undefined) => {
      if (column === 'decayed') {
        return ariaSort === 'ascending' ? ['beta', 'alpha', 'sangsu'] : ['sangsu', 'alpha', 'beta']
      }
      return ariaSort === 'ascending' ? ['alpha', 'beta', 'sangsu'] : ['sangsu', 'beta', 'alpha']
    }

    // 1. Sort by 감쇠 잔액 (Candle) — first direction
    const decayedBtn = sortButton('감쇠 잔액 (Candle)')
    expect(decayedBtn).toBeDefined()
    fireEvent.click(decayedBtn)
    await flushUi()
    const decayedSort1 = headerAriaSort('감쇠 잔액 (Candle)')
    expect(decayedSort1 === 'ascending' || decayedSort1 === 'descending').toBe(true)
    const decayedOrder1 = expectedOrderFor('decayed', decayedSort1)
    expect(rowKeepers()).toEqual(decayedOrder1)

    await pressWindowKey('j', 'KeyJ')
    expect(selectedIndex()).toBe(0)
    await pressWindowKey('ArrowDown')
    expect(selectedIndex()).toBe(1)
    await pressWindowKey('ArrowDown')
    expect(selectedIndex()).toBe(2)
    await pressWindowKey('k', 'KeyK')
    expect(selectedIndex()).toBe(1)
    await pressWindowKey('ArrowUp')
    expect(selectedIndex()).toBe(0)
    await pressWindowKey('Enter')
    expect(onNavigate).toHaveBeenLastCalledWith(keeperPath(decayedOrder1[0]!, 'portrait-candle'))

    // 2. Toggle 감쇠 잔액 (Candle) — opposite direction
    fireEvent.click(decayedBtn)
    await flushUi()
    const decayedSort2 = headerAriaSort('감쇠 잔액 (Candle)')
    expect(decayedSort2).toBe(decayedSort1 === 'ascending' ? 'descending' : 'ascending')
    const decayedOrder2 = expectedOrderFor('decayed', decayedSort2)
    expect(rowKeepers()).toEqual(decayedOrder2)

    // Previously selected row (decayedOrder1[0]) is now at the end (index 2).
    expect(selectedIndex()).toBe(2)
    await pressWindowKey('k', 'KeyK')
    expect(selectedIndex()).toBe(1)
    await pressWindowKey('ArrowUp')
    expect(selectedIndex()).toBe(0)
    await pressWindowKey('j', 'KeyJ')
    expect(selectedIndex()).toBe(1)
    await pressWindowKey('ArrowDown')
    expect(selectedIndex()).toBe(2)
    await pressWindowKey('Enter')
    expect(onNavigate).toHaveBeenLastCalledWith(keeperPath(decayedOrder2[2]!, 'portrait-candle'))

    // 3. Sort by Keeper — first direction
    const keeperBtn = sortButton('Keeper')
    expect(keeperBtn).toBeDefined()
    fireEvent.click(keeperBtn)
    await flushUi()
    const keeperSort1 = headerAriaSort('Keeper')
    expect(keeperSort1 === 'ascending' || keeperSort1 === 'descending').toBe(true)
    const keeperOrder1 = expectedOrderFor('keeper', keeperSort1)
    expect(rowKeepers()).toEqual(keeperOrder1)

    const prevKeeper = decayedOrder2[2]!
    const prevIdxInKeeper1 = keeperOrder1.indexOf(prevKeeper)
    expect(selectedIndex()).toBe(prevIdxInKeeper1)
    // Move to index 0, then step down to 1 via j
    for (let i = prevIdxInKeeper1; i > 0; i--) {
      await pressWindowKey('ArrowUp')
      expect(selectedIndex()).toBe(i - 1)
    }
    expect(selectedIndex()).toBe(0)
    await pressWindowKey('j', 'KeyJ')
    expect(selectedIndex()).toBe(1)
    await pressWindowKey('Enter')
    expect(onNavigate).toHaveBeenLastCalledWith(keeperPath(keeperOrder1[1]!, 'portrait-candle'))

    // 4. Toggle Keeper — opposite direction
    fireEvent.click(keeperBtn)
    await flushUi()
    const keeperSort2 = headerAriaSort('Keeper')
    expect(keeperSort2).toBe(keeperSort1 === 'ascending' ? 'descending' : 'ascending')
    const keeperOrder2 = expectedOrderFor('keeper', keeperSort2)
    expect(rowKeepers()).toEqual(keeperOrder2)

    // 'beta' stays at index 1 when reversing ['alpha', 'beta', 'sangsu'] <-> ['sangsu', 'beta', 'alpha']
    expect(selectedIndex()).toBe(1)
    await pressWindowKey('ArrowDown')
    expect(selectedIndex()).toBe(2)
    await pressWindowKey('k', 'KeyK')
    expect(selectedIndex()).toBe(1)
    await pressWindowKey('ArrowUp')
    expect(selectedIndex()).toBe(0)
    await pressWindowKey('Enter')
    expect(onNavigate).toHaveBeenLastCalledWith(keeperPath(keeperOrder2[0]!, 'portrait-candle'))
  })

  it('guards same-tick double Hold Release, keeps goal-b observation intact while toasting goal-a failure, and preserves epoch-scoped invalidation/toast on unmount', async () => {
    const goalInspectCalls: string[] = []
    const releaseResolvers: Array<(res: Response) => void> = []
    const releasePayloads: Record<string, unknown>[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input)
      if (url === '/api/v1/dashboard/goals/candle/hold/release' && init?.method === 'POST') {
        releasePayloads.push(JSON.parse(String(init.body ?? '{}')) as Record<string, unknown>)
        return new Promise<Response>((resolve) => { releaseResolvers.push(resolve) })
      }
      if (isCandleTabLedgerRead(input, init)) {
        return jsonResponse({
          data: gqlCandleLedgerReady({
            diagnostics: {
              unattributedCount: 0,
              backlogFencedCount: 0,
              zeroLinkedTasksGoals: 0,
              heldWindowsCount: 1,
              items: [],
            },
          }),
        })
      }
      if (isWorkspacePathsRead(input, init)) return workspacePathsReply('/work')
      if (isGoalCandleObservationRead(input, init)) {
        const parsed = parseGraphqlRequest(input, init)
        const goalId = String(parsed?.vars.goalId ?? '')
        goalInspectCalls.push(goalId)
        return jsonResponse({ data: gqlGoalCandleObserved({ goalId }) })
      }
      return jsonResponse({})
    }) as typeof fetch

    const container = document.createElement('div')
    document.body.appendChild(container)
    const onNavigate = vi.fn()
    const onInspect = vi.fn()
    render(
      html`<${CandleTab} onNavigate=${onNavigate} onInspect=${onInspect} entityId="goal-a" />`,
      { container },
    )
    await flushUi(8)

    const holdReleaseBtn = () => [...container.querySelectorAll<HTMLButtonElement>('button')]
      .find((b) => b.textContent?.trim() === 'Hold Release')
    expect(holdReleaseBtn()).toBeTruthy()
    expect(goalInspectCalls).toEqual(['goal-a'])

    // 1. Two synchronous Hold Release clicks fire exactly 1 POST
    const btn = holdReleaseBtn()!
    act(() => {
      btn.click()
      btn.click()
    })
    await flushUi()
    expect(releasePayloads).toHaveLength(1)
    expect(releasePayloads[0]).toMatchObject({ goal_id: 'goal-a' })

    // 2. Switch entityId="goal-b" while goal-a's release is still pending
    render(
      html`<${CandleTab} onNavigate=${onNavigate} onInspect=${onInspect} entityId="goal-b" />`,
      { container },
    )
    await flushUi(8)
    expect(goalInspectCalls).toEqual(['goal-a', 'goal-b'])
    expect(container.querySelector('[data-testid="candle-observation-payload"]')).not.toBeNull()

    // 3. Settle goal-a with failure -> goal-b observation stays intact, no inline error banner on goal-b, AND goal-a failure toast surfaces
    await act(async () => {
      releaseResolvers[0]!(jsonResponse({ error: 'hold already expired on goal-a' }, 409))
      await Promise.resolve()
    })
    await flushUi(8)

    expect(goalInspectCalls).toEqual(['goal-a', 'goal-b'])
    expect(container.querySelector('[data-testid="candle-observation-payload"]')).not.toBeNull()
    expect(container.querySelector('.wk-notice--err')).toBeNull()
    expect(container.textContent).toContain('goal-b')
    expect(shellToasts.value.some((t) => t.tone === 'error' && t.message.includes('goal-a'))).toBe(true)

    // 4. Start release on goal-b, switch to goal-c, settle goal-b with success -> goal-c stays intact, no re-inspect of goal-b
    const btnB = holdReleaseBtn()!
    fireEvent.click(btnB)
    await flushUi()
    expect(releasePayloads).toHaveLength(2)

    render(
      html`<${CandleTab} onNavigate=${onNavigate} onInspect=${onInspect} entityId="goal-c" />`,
      { container },
    )
    await flushUi(8)
    expect(goalInspectCalls).toEqual(['goal-a', 'goal-b', 'goal-c'])

    await act(async () => {
      releaseResolvers[1]!(jsonResponse({ outcome: 'released', goal_id: 'goal-b' }))
      await Promise.resolve()
    })
    await flushUi(8)

    expect(goalInspectCalls).toEqual(['goal-a', 'goal-b', 'goal-c'])
    expect(container.querySelector('[data-testid="candle-observation-payload"]')).not.toBeNull()
    expect(container.textContent).toContain('goal-c')
    expect(shellToasts.value.some((t) => t.tone === 'success' && t.message.includes('goal-b'))).toBe(true)

    // 5. Unmount CandleTab within the same epoch while goal-c release is pending -> still toasts & invalidates candle ledger cache
    expect(resourceCache.peek('work:candle:ledger')).toMatchObject({ kind: 'value', stale: false })
    resetShellStateForTests()
    fireEvent.click(holdReleaseBtn()!)
    await flushUi()
    expect(releasePayloads).toHaveLength(3)

    render(null, { container })
    await act(async () => {
      releaseResolvers[2]!(jsonResponse({ outcome: 'released', goal_id: 'goal-c' }))
      await Promise.resolve()
    })
    await flushUi(8)

    expect(goalInspectCalls).toEqual(['goal-a', 'goal-b', 'goal-c'])
    expect(shellToasts.value.some((t) => t.tone === 'success' && t.message.includes('goal-c'))).toBe(true)
    expect(resourceCache.peek('work:candle:ledger')).toMatchObject({ kind: 'value', stale: true })
  })
})
