// @vitest-environment jsdom

import { act, fireEvent, render, waitFor } from '@testing-library/react'
import { commitLocalUpdate } from 'relay-runtime'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { getRelayEnvironment, resetRelayEnvironmentForTest } from '../../core/relay-environment'
import {
  authSession,
  releaseAllViewStreams,
  resetAuthStateForTests,
  resetObserverStateForTests,
  resetTimeWindowForTests,
  resourceCache,
} from '../../core'
import { keeperPath } from '../../routes/paths'
import { makeSignedInSession } from '../../test-support/auth-session'
import { isProviderUsageHistoryGqlUrl, providerUsageHistoryFromLegacy } from '../../test-support/runtime-accounts-graphql'
import { toolSeriesGqlBody } from '../../test-support/tool-series-graphql'
import { EfficiencyTab, humanCacheEntryStateLabel } from './efficiency-tab'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

function isGraphqlOp(url: string, opName: string): boolean {
  return url.includes('/graphql') && url.includes(opName)
}

function mockEfficiencyResponses(overrides?: {
  readonly cacheEntryDetails?: readonly Record<string, unknown>[]
  readonly cacheCounts?: {
    readonly entries?: number
    readonly fresh?: number
    readonly stale?: number
    readonly expired?: number
    readonly computing?: number
    readonly hitRatio?: number
  }
}) {
  const entryDetails = overrides?.cacheEntryDetails ?? [
    {
      __typename: 'DashboardCacheReadyEntry',
      key: 'alpha:fresh',
      state: 'FRESH',
      ttlRemainingMs: 1200,
      staleRemainingMs: 5000,
    },
    {
      __typename: 'DashboardCacheReadyEntry',
      key: 'beta:stale',
      state: 'STALE',
      ttlRemainingMs: 0,
      staleRemainingMs: 3000,
    },
    {
      __typename: 'DashboardCacheReadyEntry',
      key: 'gamma:expired',
      state: 'EXPIRED',
      ttlRemainingMs: 0,
      staleRemainingMs: 0,
    },
    {
      __typename: 'DashboardCacheComputingEntry',
      key: 'delta:computing',
      computingForMs: 420,
      hasStaleFallback: true,
    },
  ]

  globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
    const url = String(input)
    if (isGraphqlOp(url, 'EfficiencyTabCacheStatsQuery')) {
      return jsonResponse({
        data: {
          cacheStats: {
            entries: overrides?.cacheCounts?.entries ?? entryDetails.length,
            fresh: overrides?.cacheCounts?.fresh ?? 1,
            stale: overrides?.cacheCounts?.stale ?? 1,
            expired: overrides?.cacheCounts?.expired ?? 1,
            computing: overrides?.cacheCounts?.computing ?? 1,
            maxEntries: 64,
            hitsTotal: 88,
            missesTotal: 12,
            hitRatio: overrides?.cacheCounts?.hitRatio ?? 0.88,
            timeoutCircuitOpen: 0,
            timeoutCircuitTracked: 4,
            entriesTruncatedTo: 50,
            entryDetails,
          },
        },
      })
    }
    if (isGraphqlOp(url, 'EfficiencyTabModelsMetricsQuery')) {
      const rawVars = new URL(url, window.location.origin).searchParams.get('variables')
      const vars = rawVars ? JSON.parse(rawVars) as { windowMinutes: number; bucketMinutes: number } : { windowMinutes: 1440, bucketMinutes: 60 }
      return jsonResponse({
        data: {
          modelsMetrics: {
            windowMinutes: vars.windowMinutes,
            bucketMinutes: vars.bucketMinutes,
            totalEntries: 0,
            totalErrorEntries: 0,
            models: [],
          },
        },
      })
    }
    if (isGraphqlOp(url, 'RuntimeToolSeriesQuery')) {
      return jsonResponse(toolSeriesGqlBody(url))
    }
    if (isProviderUsageHistoryGqlUrl(url)) {
      return jsonResponse(providerUsageHistoryFromLegacy({ points: [] }))
    }
    if (url.startsWith('/api/v1/exact-lane/runs')) {
      return jsonResponse({ runs: [] })
    }
    if (isGraphqlOp(url, 'EfficiencyTabKeeperCostsQuery')) {
      return jsonResponse({
        data: {
          keeperCosts: {
            generatedAt: 1_700_003_600,
            windowMinutes: 1440,
            keepers: [
              {
                keeperName: 'alpha-spend-err',
                sampleCount: 4,
                totalTokens: 4200,
                totalCostUsd: 0.42,
                tokensSamples: { reported: 4 },
                costSamples: { reported: 4, unreported: 0 },
                totalInputTokens: 3200,
                totalOutputTokens: 1000,
                p50LatencyMs: 300,
                p95LatencyMs: 800,
              },
              {
                keeperName: 'beta-free-clean',
                sampleCount: 2,
                totalTokens: 1500,
                totalCostUsd: 0,
                tokensSamples: { reported: 2 },
                costSamples: { reported: 2, unreported: 0 },
                totalInputTokens: 1200,
                totalOutputTokens: 300,
                p50LatencyMs: 200,
                p95LatencyMs: 500,
              },
              {
                keeperName: 'gamma-unreported-err',
                sampleCount: 3,
                totalTokens: 2100,
                totalCostUsd: null,
                tokensSamples: { reported: 3 },
                costSamples: { reported: 0, unreported: 3 },
                totalInputTokens: 1800,
                totalOutputTokens: 300,
                p50LatencyMs: 250,
                p95LatencyMs: 650,
              },
            ],
          },
        },
      })
    }
    if (isGraphqlOp(url, 'EfficiencyTabKeeperEfficiencyQuery')) {
      return jsonResponse({
        data: {
          keeperEfficiency: {
            month: '2026-12',
            generatedAt: 1_700_003_600,
            daysCovered: 12,
            fleet: {
              turnsTotal: 15,
              callsPerTurn: 2,
              toolSPerTurn: 1,
              outputTokensPerTurn: 200,
              inputTokensPerTurn: 800,
              costUsdPerTurn: 0.03,
              costComplete: false,
            },
            keepers: [
              {
                keeper: 'alpha-spend-err',
                turns: 6,
                inputTokens: 3200,
                outputTokens: 1000,
                cacheReadTokens: 2400,
                cachePairedReadTokens: 2400,
                cachePairedInputTokens: 3200,
                cacheHitPct: 75,
                costUsd: 0.42,
                costComplete: true,
                calls: 12,
                failed: 2,
                deferred: 0,
                toolMs: 1200,
              },
              {
                keeper: 'beta-free-clean',
                turns: 4,
                inputTokens: 1200,
                outputTokens: 300,
                cacheReadTokens: 600,
                cachePairedReadTokens: 600,
                cachePairedInputTokens: 1200,
                cacheHitPct: 50,
                costUsd: 0,
                costComplete: true,
                calls: 4,
                failed: 0,
                deferred: 0,
                toolMs: 400,
              },
              {
                keeper: 'gamma-unreported-err',
                turns: 5,
                inputTokens: 1800,
                outputTokens: 300,
                cacheReadTokens: 900,
                cachePairedReadTokens: 900,
                cachePairedInputTokens: 1800,
                cacheHitPct: 50,
                costUsd: 0,
                costComplete: false,
                calls: 8,
                failed: 1,
                deferred: 0,
                toolMs: 900,
              },
            ],
          },
        },
      })
    }
    return jsonResponse({})
  }) as typeof fetch
}

describe('EfficiencyTab UX & keyboard navigation', () => {
  let container: HTMLDivElement
  let originalFetch: typeof globalThis.fetch

  beforeEach(() => {
    originalFetch = globalThis.fetch
    if (typeof (globalThis as Record<string, unknown>).Path2D === 'undefined') {
      class StubPath2D {
        moveTo() {}
        lineTo() {}
        rect() {}
        arc() {}
        closePath() {}
        addPath() {}
      }
      ;(globalThis as Record<string, unknown>).Path2D = StubPath2D
    }
    vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockImplementation(() => ({
      save: () => {},
      restore: () => {},
      scale: () => {},
      clearRect: () => {},
      fillRect: () => {},
      strokeRect: () => {},
      beginPath: () => {},
      closePath: () => {},
      moveTo: () => {},
      lineTo: () => {},
      rect: () => {},
      arc: () => {},
      clip: () => {},
      fill: () => {},
      stroke: () => {},
      setLineDash: () => {},
      translate: () => {},
      rotate: () => {},
      fillText: () => {},
      strokeText: () => {},
      measureText: (t: string) => ({ width: t.length * 7 }),
      createLinearGradient: () => ({ addColorStop: () => {} }),
      drawImage: () => {},
      font: '11px monospace',
      fillStyle: '',
      strokeStyle: '',
      lineWidth: 1,
      lineJoin: 'round',
      lineCap: 'butt',
      textAlign: 'left',
      textBaseline: 'alphabetic',
      globalAlpha: 1,
    }) as unknown as CanvasRenderingContext2D)
    vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockImplementation(function (this: HTMLElement) {
      if (this.classList.contains('vlist') || this.classList.contains('dtable-scroll')) return 400
      return 0
    })
    vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockImplementation(function (this: HTMLElement) {
      if (this.classList.contains('vlist') || this.classList.contains('dtable-scroll')) return 1100
      return 0
    })
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    authSession.value = makeSignedInSession({ role: 'admin' })
    resetObserverStateForTests()
    resetTimeWindowForTests('24h')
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
    resetRelayEnvironmentForTest()
    globalThis.fetch = originalFetch
    vi.restoreAllMocks()
  })

  it('humanizes cache entry states with raw title, Korean-first panel headings, cache filter, empty row, and Escape clear', async () => {
    expect(humanCacheEntryStateLabel('fresh')).toBe('신선')
    expect(humanCacheEntryStateLabel('stale')).toBe('유예 (stale)')
    expect(humanCacheEntryStateLabel('expired')).toBe('만료')
    expect(humanCacheEntryStateLabel('computing')).toBe('계산 중')

    mockEfficiencyResponses()
    render(html`<${EfficiencyTab} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })

    await waitFor(() => {
      expect(container.querySelectorAll('[data-testid="efficiency-cache-entry-row"]')).toHaveLength(4)
    })

    // Bilingual Korean-first chart titles
    const headings = Array.from(container.querySelectorAll('.uplot-grid-2x2 h2')).map((h) => h.textContent?.trim())
    expect(headings).toEqual([
      '1. 프롬프트 캐시 적중률 & 대시보드 캐시 (Cache Hit %)',
      '2. 토큰 속도 vs 비용 (Velocity vs Spend)',
      '3. 429 / 쿼터 쿨다운 압력 (Cooldown Pressure)',
      '4. 도구 오류율 & 호출량 (Tool Error Rate)',
    ])

    // Summary uses 유예 instead of raw stale while preserving 88.0% and counts
    const summary = container.querySelector('[data-testid="efficiency-cache-stats-summary"]')?.textContent ?? ''
    expect(summary).toContain('88.0%')
    expect(summary).toContain('신선 1 · 유예 1 · 만료 1 · 계산 중 1')

    // Rows render humanized labels with raw state in title
    const rowStateCell = (key: string) =>
      container.querySelector(`[data-testid="efficiency-cache-entry-row"][data-cache-key="${key}"] td:nth-child(2)`)

    expect(rowStateCell('alpha:fresh')?.textContent).toBe('신선')
    expect(rowStateCell('alpha:fresh')?.getAttribute('title')).toBe('fresh')
    expect(rowStateCell('beta:stale')?.textContent).toBe('유예 (stale)')
    expect(rowStateCell('beta:stale')?.getAttribute('title')).toBe('stale')
    expect(rowStateCell('gamma:expired')?.textContent).toBe('만료')
    expect(rowStateCell('gamma:expired')?.getAttribute('title')).toBe('expired')
    expect(rowStateCell('delta:computing')?.textContent).toBe('계산 중')
    expect(rowStateCell('delta:computing')?.getAttribute('title')).toBe('computing')

    const cacheInput = container.querySelector('input[aria-label="캐시 키 필터"]') as HTMLInputElement
    expect(cacheInput).not.toBeNull()

    // Filter by Korean humanized state
    fireEvent.change(cacheInput, { target: { value: '유예' } })
    await waitFor(() => {
      const rows = container.querySelectorAll('[data-testid="efficiency-cache-entry-row"]')
      expect(rows).toHaveLength(1)
      expect(rows[0]?.getAttribute('data-cache-key')).toBe('beta:stale')
    })
    expect(container.querySelector('.ap-disclosure-body')?.textContent).toContain('1 / 4')

    // Live Relay update surfaces a previously filtered-out entry immediately
    act(() => {
      commitLocalUpdate(getRelayEnvironment(), (store) => {
        const stats = store.getRoot().getLinkedRecord('cacheStats')
        const details = stats?.getLinkedRecords('entryDetails')
        details?.[0]?.setValue('STALE', 'state')
      })
    })
    await waitFor(() => {
      expect(container.querySelectorAll('[data-testid="efficiency-cache-entry-row"]')).toHaveLength(2)
      expect(container.querySelector('.ap-disclosure-body')?.textContent).toContain('2 / 4')
    })

    // Filter by cache key
    fireEvent.change(cacheInput, { target: { value: 'delta:computing' } })
    await waitFor(() => {
      const rows = container.querySelectorAll('[data-testid="efficiency-cache-entry-row"]')
      expect(rows).toHaveLength(1)
      expect(rows[0]?.getAttribute('data-cache-key')).toBe('delta:computing')
    })

    // Empty match shows single colSpan=3 empty row
    fireEvent.change(cacheInput, { target: { value: 'no-such-cache-key' } })
    await waitFor(() => {
      expect(container.querySelectorAll('[data-testid="efficiency-cache-entry-row"]')).toHaveLength(0)
      const emptyCell = container.querySelector('[data-testid="efficiency-cache-entries-table"] tbody td')
      expect(emptyCell?.getAttribute('colspan')).toBe('3')
      expect(emptyCell?.textContent).toBe('검색 조건에 맞는 캐시 항목이 없습니다.')
    })

    // IME Escape does not clear
    fireEvent.keyDown(cacheInput, { key: 'Escape', isComposing: true })
    expect(cacheInput.value).toBe('no-such-cache-key')

    // Committed Escape clears and stops propagation
    const escapeEvent = new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true })
    const parentSpy = vi.fn()
    document.addEventListener('keydown', parentSpy)
    act(() => {
      cacheInput.dispatchEvent(escapeEvent)
    })
    document.removeEventListener('keydown', parentSpy)
    expect(escapeEvent.defaultPrevented).toBe(true)
    expect(parentSpy).not.toHaveBeenCalled()
    await waitFor(() => {
      expect(cacheInput.value).toBe('')
      expect(container.querySelectorAll('[data-testid="efficiency-cache-entry-row"]')).toHaveLength(4)
    })

    // Escape on empty input does not preventDefault or stopPropagation
    const emptyEsc = new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true })
    const emptyParentSpy = vi.fn()
    document.addEventListener('keydown', emptyParentSpy)
    act(() => {
      cacheInput.dispatchEvent(emptyEsc)
    })
    document.removeEventListener('keydown', emptyParentSpy)
    expect(emptyEsc.defaultPrevented).toBe(false)
    expect(emptyParentSpy).toHaveBeenCalledTimes(1)
  })

  it('supports / search focus, Escape clear, quick filters with aria-pressed and active count, and empty filter copy', async () => {
    mockEfficiencyResponses()
    render(html`<${EfficiencyTab} subroute="efficiency" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })

    await waitFor(() => {
      expect(container.textContent).toContain('alpha-spend-err')
      expect(container.textContent).toContain('beta-free-clean')
      expect(container.textContent).toContain('gamma-unreported-err')
    })

    const searchInput = container.querySelector('input[data-shortcut-search="true"][aria-label="Keeper 비용·효율 검색"]') as HTMLInputElement
    expect(searchInput).not.toBeNull()

    // Pressing / focuses the Keeper search input
    fireEvent.keyDown(window, { key: '/' })
    expect(document.activeElement).toBe(searchInput)

    const filterGroup = container.querySelector('[role="group"][aria-label="Keeper 비용·효율 필터"]')!
    const buttons = Array.from(filterGroup.querySelectorAll('button'))
    expect(buttons.map((b) => b.textContent?.trim())).toEqual([
      '전체 (3)',
      '도구 실패 있음 (2)',
      '비용 발생 (1)',
    ])
    expect(buttons[0]?.getAttribute('aria-pressed')).toBe('true')
    expect(buttons[1]?.getAttribute('aria-pressed')).toBe('false')
    expect(buttons[2]?.getAttribute('aria-pressed')).toBe('false')

    // Filter: 도구 실패 있음
    fireEvent.click(buttons[1]!)
    await waitFor(() => {
      expect(buttons[1]?.getAttribute('aria-pressed')).toBe('true')
      expect(container.textContent).toContain('alpha-spend-err')
      expect(container.textContent).toContain('gamma-unreported-err')
      expect(container.textContent).not.toContain('beta-free-clean')
      expect(container.textContent).toContain('2 / 3')
    })

    // Filter: 비용 발생
    fireEvent.click(buttons[2]!)
    await waitFor(() => {
      expect(buttons[2]?.getAttribute('aria-pressed')).toBe('true')
      expect(container.textContent).toContain('alpha-spend-err')
      expect(container.textContent).not.toContain('beta-free-clean')
      expect(container.textContent).not.toContain('gamma-unreported-err')
      expect(container.textContent).toContain('1 / 3')
    })

    // Search narrowing to 0 shows contextual empty message
    fireEvent.change(searchInput, { target: { value: 'missing-keeper' } })
    await waitFor(() => {
      expect(container.textContent).toContain('필터 조건에 맞는 Keeper가 없습니다.')
      expect(container.textContent).toContain('0 / 3')
    })

    // Escape clears search only when non-empty
    fireEvent.keyDown(searchInput, { key: 'Escape' })
    await waitFor(() => {
      expect(searchInput.value).toBe('')
      expect(container.textContent).toContain('alpha-spend-err')
      expect(container.textContent).toContain('1 / 3')
    })
  })

  it('handles IME/editable/modal-safe j/k/ArrowDown/ArrowUp row selection, stale reset, and Enter / click navigation', async () => {
    mockEfficiencyResponses()
    const onNavigate = vi.fn()
    render(html`<${EfficiencyTab} subroute="efficiency" onNavigate=${onNavigate} onInspect=${vi.fn()} />`, { container })

    const keeperRows = () => Array.from(container.querySelectorAll<HTMLTableRowElement>('.dtable-wrap tbody tr'))
    await waitFor(() => {
      expect(keeperRows()).toHaveLength(3)
    })

    const searchInput = container.querySelector('input[data-shortcut-search="true"][aria-label="Keeper 비용·효율 검색"]') as HTMLInputElement

    // Typing j inside search input does not select any row
    fireEvent.keyDown(searchInput, { key: 'j' })
    expect(container.querySelector('.dtable-wrap tbody tr[data-selected="true"]')).toBeNull()

    // IME composition and modal dialog suppress keyboard navigation
    fireEvent.keyDown(window, { key: 'j', isComposing: true })
    expect(container.querySelector('.dtable-wrap tbody tr[data-selected="true"]')).toBeNull()

    const dialog = document.createElement('div')
    dialog.setAttribute('role', 'dialog')
    dialog.setAttribute('aria-modal', 'true')
    document.body.appendChild(dialog)
    fireEvent.keyDown(window, { key: 'j' })
    expect(container.querySelector('.dtable-wrap tbody tr[data-selected="true"]')).toBeNull()
    dialog.remove()

    // Move selection with j / ArrowDown / k / ArrowUp
    fireEvent.keyDown(window, { key: 'j' })
    await waitFor(() => {
      expect(keeperRows()[0]?.getAttribute('data-selected')).toBe('true')
    })

    fireEvent.keyDown(window, { key: 'ArrowDown' })
    await waitFor(() => {
      expect(keeperRows()[1]?.getAttribute('data-selected')).toBe('true')
    })

    fireEvent.keyDown(window, { key: 'k' })
    await waitFor(() => {
      expect(keeperRows()[0]?.getAttribute('data-selected')).toBe('true')
    })

    fireEvent.keyDown(window, { key: 'ArrowUp' })
    await waitFor(() => {
      expect(keeperRows()[0]?.getAttribute('data-selected')).toBe('true')
    })

    // Enter navigates once to the selected keeper's chat tab
    fireEvent.keyDown(keeperRows()[0]!, { key: 'Enter' })
    expect(onNavigate).toHaveBeenCalledTimes(1)
    expect(onNavigate).toHaveBeenCalledWith(keeperPath('alpha-spend-err', 'chat'))

    // Filtering out the selected row clears stale selection
    fireEvent.keyDown(window, { key: 'j' })
    await waitFor(() => {
      expect(keeperRows()[1]?.getAttribute('data-selected')).toBe('true')
    })
    fireEvent.change(searchInput, { target: { value: 'alpha' } })
    await waitFor(() => {
      expect(keeperRows()).toHaveLength(1)
      expect(container.querySelector('.dtable-wrap tbody tr[data-selected="true"]')).toBeNull()
    })

    // Clicking a row navigates to that keeper's chat tab
    fireEvent.click(keeperRows()[0]!)
    expect(onNavigate).toHaveBeenCalledTimes(2)
    expect(onNavigate).toHaveBeenLastCalledWith(keeperPath('alpha-spend-err', 'chat'))
  })

  it('follows column sort order for j/k/ArrowDown/ArrowUp and Enter navigation', async () => {
    mockEfficiencyResponses()
    const onNavigate = vi.fn()
    render(html`<${EfficiencyTab} subroute="efficiency" onNavigate=${onNavigate} onInspect=${vi.fn()} />`, { container })

    const keeperRows = () => Array.from(container.querySelectorAll<HTMLTableRowElement>('.dtable-wrap tbody tr'))
    const rowNames = () => keeperRows().map((row) => row.querySelector('td')?.textContent?.trim() ?? '')
    const findSortButton = (label: string) =>
      Array.from(container.querySelectorAll<HTMLButtonElement>('.dtable-wrap thead button.dtable-sort-btn'))
        .find((btn) => btn.querySelector('.dtable-sort-label')?.textContent?.trim() === label) ?? null
    const selectedIndex = () => keeperRows().findIndex((row) => row.getAttribute('data-selected') === 'true')

    await waitFor(() => {
      expect(keeperRows()).toHaveLength(3)
    })

    const sortBySpend = findSortButton('비용 (24h USD)')
    const sortByErrors = findSortButton('월간 도구 실패')
    expect(sortBySpend).not.toBeNull()
    expect(sortByErrors).not.toBeNull()

    const initialOrder = rowNames()
    expect(initialOrder).toHaveLength(3)

    const spendHeader = sortBySpend!.closest('th')!
    const errorsHeader = sortByErrors!.closest('th')!

    // Sort by 비용 (24h USD) — verify both descending and ascending visual orders
    fireEvent.click(sortBySpend!)
    await waitFor(() => {
      expect(spendHeader.getAttribute('aria-sort')).toBe('descending')
    })
    const spendDescOrder = rowNames()
    expect(spendDescOrder[0]).toContain('alpha-spend-err')
    expect(spendDescOrder[1]).toContain('beta-free-clean')
    expect(spendDescOrder[2]).toContain('gamma-unreported-err')

    fireEvent.keyDown(window, { key: 'j' })
    await waitFor(() => {
      expect(selectedIndex()).toBe(0)
    })
    fireEvent.keyDown(window, { key: 'ArrowDown' })
    await waitFor(() => {
      expect(selectedIndex()).toBe(1)
    })
    fireEvent.keyDown(window, { key: 'j' })
    await waitFor(() => {
      expect(selectedIndex()).toBe(2)
    })
    fireEvent.keyDown(window, { key: 'k' })
    await waitFor(() => {
      expect(selectedIndex()).toBe(1)
    })
    fireEvent.keyDown(window, { key: 'ArrowUp' })
    await waitFor(() => {
      expect(selectedIndex()).toBe(0)
    })
    fireEvent.keyDown(window, { key: 'Enter' })
    expect(onNavigate).toHaveBeenLastCalledWith(keeperPath('alpha-spend-err', 'chat'))

    // Toggle 비용 (24h USD) to ascending
    fireEvent.click(sortBySpend!)
    await waitFor(() => {
      expect(spendHeader.getAttribute('aria-sort')).toBe('ascending')
    })
    const spendAscOrder = rowNames()
    expect(spendAscOrder[0]).toContain('gamma-unreported-err')
    expect(spendAscOrder[1]).toContain('beta-free-clean')
    expect(spendAscOrder[2]).toContain('alpha-spend-err')

    // Selected keeper 'alpha-spend-err' moved from index 0 to index 2 after sort toggle
    fireEvent.keyDown(window, { key: 'k' })
    await waitFor(() => {
      expect(selectedIndex()).toBe(1)
    })
    fireEvent.keyDown(window, { key: 'ArrowUp' })
    await waitFor(() => {
      expect(selectedIndex()).toBe(0)
    })
    fireEvent.keyDown(window, { key: 'Enter' })
    expect(onNavigate).toHaveBeenLastCalledWith(keeperPath('gamma-unreported-err', 'chat'))

    // Sort by 월간 도구 실패 — descending (2, 1, 0)
    fireEvent.click(sortByErrors!)
    await waitFor(() => {
      expect(errorsHeader.getAttribute('aria-sort')).toBe('descending')
    })
    const errorsDescOrder = rowNames()
    expect(errorsDescOrder[0]).toContain('alpha-spend-err')
    expect(errorsDescOrder[1]).toContain('gamma-unreported-err')
    expect(errorsDescOrder[2]).toContain('beta-free-clean')

    // Selected keeper 'gamma-unreported-err' is now at index 1
    fireEvent.keyDown(window, { key: 'j' })
    await waitFor(() => {
      expect(selectedIndex()).toBe(2)
    })
    fireEvent.keyDown(window, { key: 'ArrowUp' })
    await waitFor(() => {
      expect(selectedIndex()).toBe(1)
    })
    fireEvent.keyDown(window, { key: 'ArrowDown' })
    await waitFor(() => {
      expect(selectedIndex()).toBe(2)
    })
    fireEvent.keyDown(window, { key: 'Enter' })
    expect(onNavigate).toHaveBeenLastCalledWith(keeperPath('beta-free-clean', 'chat'))

    // Toggle 월간 도구 실패 to ascending (0, 1, 2)
    fireEvent.click(sortByErrors!)
    await waitFor(() => {
      expect(errorsHeader.getAttribute('aria-sort')).toBe('ascending')
    })
    const errorsAscOrder = rowNames()
    expect(errorsAscOrder[0]).toContain('beta-free-clean')
    expect(errorsAscOrder[1]).toContain('gamma-unreported-err')
    expect(errorsAscOrder[2]).toContain('alpha-spend-err')

    fireEvent.keyDown(window, { key: 'ArrowDown' })
    await waitFor(() => {
      expect(selectedIndex()).toBe(1)
    })
    fireEvent.keyDown(window, { key: 'k' })
    await waitFor(() => {
      expect(selectedIndex()).toBe(0)
    })
    fireEvent.keyDown(window, { key: 'j' })
    await waitFor(() => {
      expect(selectedIndex()).toBe(1)
    })
    fireEvent.keyDown(window, { key: 'Enter' })
    expect(onNavigate).toHaveBeenLastCalledWith(keeperPath('gamma-unreported-err', 'chat'))
  })
})
