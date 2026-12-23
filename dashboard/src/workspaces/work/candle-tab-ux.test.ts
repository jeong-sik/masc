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
import { makeSignedInSession } from '../../test-support/auth-session'
import { parseGraphqlRequest } from '../../test-support/graphql-request'
import {
  gqlCandleLedgerReady,
  gqlGoalCandleObserved,
  isCandleTabLedgerRead,
  isGoalCandleObservationRead,
} from '../../test-support/candle-graphql'
import { renderInShell as render } from '../../test-support/relay-shell'
import {
  CandleTab,
  humanDiagnosticKindLabel,
  humanHalfLifeModeLabel,
  humanPolicyConfigLabel,
  humanPricingModeLabel,
  humanSlotLabel,
} from './candle-tab'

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
    decayedMilli: '42500.5',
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
    if (url === '/health?full=1') {
      return jsonResponse({ paths: { effective_base_path: '/work', effective_masc_root: '/work/.masc' } })
    }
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

  it('humanizes policy, pricing, half-life, diagnostic, and slot labels with unknown passthrough', () => {
    expect(humanPolicyConfigLabel('enabled')).toBe('활성')
    expect(humanPolicyConfigLabel('disabled')).toBe('비활성')
    expect(humanPolicyConfigLabel('off')).toBe('꺼짐')
    expect(humanPolicyConfigLabel('custom_cfg')).toBe('custom_cfg')

    expect(humanPricingModeLabel('dynamic')).toBe('동적 가격')
    expect(humanPricingModeLabel('supply_scaled')).toBe('공급 연동')
    expect(humanPricingModeLabel('fixed')).toBe('고정 가격')
    expect(humanPricingModeLabel('static')).toBe('고정 가격')
    expect(humanPricingModeLabel('disabled')).toBe('비활성')
    expect(humanPricingModeLabel('off')).toBe('꺼짐')
    expect(humanPricingModeLabel('custom_mode')).toBe('custom_mode')

    expect(humanHalfLifeModeLabel('exponential')).toBe('지수 감쇠')
    expect(humanHalfLifeModeLabel('decay')).toBe('지수 감쇠')
    expect(humanHalfLifeModeLabel('linear')).toBe('선형 감쇠')
    expect(humanHalfLifeModeLabel('none')).toBe('감쇠 없음')
    expect(humanHalfLifeModeLabel('disabled')).toBe('감쇠 없음')
    expect(humanHalfLifeModeLabel('off')).toBe('감쇠 없음')
    expect(humanHalfLifeModeLabel('custom_hl')).toBe('custom_hl')

    expect(humanDiagnosticKindLabel('candidate_window_held')).toBe('지급 보류')
    expect(humanDiagnosticKindLabel('unattributed')).toBe('귀속 미상')
    expect(humanDiagnosticKindLabel('unattributed_window')).toBe('귀속 미상')
    expect(humanDiagnosticKindLabel('backlog_fenced')).toBe('백로그 격리')
    expect(humanDiagnosticKindLabel('custom_diag')).toBe('custom_diag')

    expect(humanSlotLabel('face')).toBe('얼굴')
    expect(humanSlotLabel('neck')).toBe('목')
    expect(humanSlotLabel('head')).toBe('머리')
    expect(humanSlotLabel('hand')).toBe('손')
    expect(humanSlotLabel('base')).toBe('기본')
    expect(humanSlotLabel('back')).toBe('배경')
    expect(humanSlotLabel('wing')).toBe('wing')
  })

  it('renders humanized policy, diagnostic, and slot labels while preserving raw wire values in title', async () => {
    const { container } = mountCandleTab({
      ledgerOverrides: {
        policy: {
          configuration: 'ENABLED',
          disabledReason: null,
          pricingMode: 'FIXED',
          halfLife: { mode: 'DECAY', halfLifeHours: 168, halfLifeSec: 604800 },
        },
        balances: SAMPLE_BALANCES,
        diagnostics: {
          unattributedCount: 1,
          backlogFencedCount: 0,
          zeroLinkedTasksGoals: 0,
          heldWindowsCount: 1,
          items: [
            {
              goalId: 'goal-held-1',
              title: '보류된 Goal',
              kind: 'CANDIDATE_WINDOW_HELD',
              reason: null,
              observation: '대기 중',
              linkedTaskCount: 1,
              candidateTaskCount: null,
              candidateKeeperCount: null,
              atUnix: 1732430000,
              diagnosticHint: '보류 확인 필요',
            },
            {
              goalId: 'goal-unattr-1',
              title: '미귀속 Goal',
              kind: 'UNATTRIBUTED',
              reason: 'NO_CANDIDATES',
              observation: '후보 없음',
              linkedTaskCount: 0,
              candidateTaskCount: 0,
              candidateKeeperCount: 0,
              atUnix: 1732430100,
              diagnosticHint: '연결 작업 확인 필요',
            },
          ],
        },
      },
    })
    await flushUi()

    expect(container.querySelector('[data-testid="work-candle-tab"]')).not.toBeNull()
    expect(container.textContent).toContain('감쇠 유통량 vs 누적 발행 (Supply Trend)')
    expect(container.textContent).toContain('이벤트 0건')
    expect(container.textContent).toContain('반감기 감쇠 정책')
    expect(container.textContent).toContain('Keeper Candle 리더보드 (3)')
    expect(container.textContent).toContain('미귀속 · 백로그 격리 진단 및 보류 해제')
    expect(container.textContent).toContain('보류 1 · 미귀속 1 ▸')

    const policyBadge = container.querySelector('[aria-label="반감기 감쇠 정책"] .wk-badge')
    expect(policyBadge?.textContent?.trim()).toBe('활성 · 고정 가격')
    expect(policyBadge?.getAttribute('title')).toBe('enabled · fixed')

    const halfLifeValue = container.querySelector('[title="decay"]')
    expect(halfLifeValue?.textContent?.trim()).toBe('지수 감쇠')

    const diagBadges = [...container.querySelectorAll('.wk-diag-row .wk-badge')]
    expect(diagBadges.map((el) => el.textContent?.trim())).toEqual(['지급 보류', '귀속 미상'])
    expect(diagBadges.map((el) => el.getAttribute('title'))).toEqual(['candidate_window_held', 'unattributed'])

    const headSlot = container.querySelector('span[title="head:crown"]')
    expect(headSlot?.textContent?.trim()).toBe('머리: crown')
    const backSlot = container.querySelector('span[title="back:cape"]')
    expect(backSlot?.textContent?.trim()).toBe('배경: cape')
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
})
