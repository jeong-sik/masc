// @vitest-environment jsdom

import { parseGraphqlRequest } from '../../test-support/graphql-request'
import { fireEvent, render, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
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
import { modelWindow } from '../../test-support/tool-series-graphql'
import { UsageTab } from './usage-tab'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

interface UsageAnswer {
  /** What every Keeper's day cost; left out, the Keepers differ. */
  readonly costUsd?: number | null
  readonly buckets?: readonly { readonly ts_start: number; readonly cost: number | null }[]
}

function modelOf(buckets: NonNullable<UsageAnswer['buckets']>) {
  const answered = { entryCount: 1, successCount: 1, errorCount: 0, unobservedOutcomeCount: 0, p50LatencyMs: 900, p95LatencyMs: 900 }
  return {
    ...answered,
    modelId: 'model-a',
    entryCount: buckets.length,
    successCount: buckets.length,
    totalCostUsd: null,
    totalToolCalls: 0,
    buckets: buckets.map((b) => ({ ...answered, tsStart: b.ts_start, errorRate: 0, totalCostUsd: b.cost })),
  }
}

function mockUsageResponses({ costUsd, buckets = [] }: UsageAnswer = {}) {
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    const relay = parseGraphqlRequest(url, init)
    const operation = relay?.op ?? null
    if (operation === 'UsageTabModelsMetricsQuery') {
      const vars = modelWindow(relay?.vars)
      return jsonResponse({
        data: {
          modelsMetrics: {
            windowMinutes: vars.windowMinutes,
            bucketMinutes: vars.bucketMinutes,
            totalEntries: buckets.length,
            totalErrorEntries: 0,
            models: buckets.length > 0 ? [modelOf(buckets)] : [],
          },
        },
      })
    }
    if (operation === 'UsageKeepersCostsQuery') {
      return jsonResponse({
        data: {
          keeperCosts: {
            generatedAt: 1_700_003_600,
            windowMinutes: 1440,
            keepers: [
              {
                keeperName: 'alpha-spend',
                recordsRead: 'COMPLETE',
                sampleCount: 4,
                totalTokens: 4200,
                totalCostUsd: 0.42,
                tokensSamples: { reported: 2, unreported: 1, unread: 1 },
                costSamples: { reported: 4, unreported: 0, unread: 0 },
                cacheHitPct: 99.999,
                p95LatencyMs: 800,
              },
              {
                keeperName: 'beta-free',
                recordsRead: 'COMPLETE',
                sampleCount: 2,
                totalTokens: 1500,
                totalCostUsd: 0,
                tokensSamples: { reported: 2, unreported: 0, unread: 0 },
                costSamples: { reported: 1, unreported: 1, unread: 0 },
                cacheHitPct: 75,
                p95LatencyMs: 500,
              },
              {
                keeperName: 'delta-rested',
                recordsRead: 'COMPLETE',
                sampleCount: 0,
                totalTokens: null,
                totalCostUsd: null,
                tokensSamples: { reported: 0, unreported: 0, unread: 0 },
                costSamples: { reported: 0, unreported: 0, unread: 0 },
                cacheHitPct: null,
                p95LatencyMs: null,
              },
              {
                keeperName: 'gamma-unreported',
                recordsRead: 'PARTIAL',
                sampleCount: 3,
                totalTokens: 2100,
                totalCostUsd: null,
                tokensSamples: { reported: 3, unreported: 0, unread: 0 },
                costSamples: { reported: 0, unreported: 3, unread: 0 },
                cacheHitPct: 75,
                p95LatencyMs: 650,
              },
            ].map(row => costUsd === undefined || row.sampleCount === 0 ? row : {
              ...row, totalCostUsd: costUsd,
              costSamples: {
                reported: costUsd === null ? 0 : row.sampleCount,
                unreported: costUsd === null ? row.sampleCount : 0,
                unread: 0,
              },
            }),
          },
        },
      })
    }
    return jsonResponse({})
  }) as typeof fetch
}

describe('UsageTab UX & keyboard navigation', () => {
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

  it('lists the Keepers that worked today, the one that used the most first', async () => {
    mockUsageResponses()
    render(html`<${UsageTab} subroute="usage" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })

    await waitFor(() => {
      const names = Array.from(container.querySelectorAll('.dtable-wrap tbody tr'), (row) => row.querySelector('td')?.textContent ?? '')
      expect(names).toHaveLength(3)
      expect(names[0]).toContain('토큰 부분 합계 2건 · 미보고 1건 · 읽기 불가 1건')
      expect(names[1]).toContain('일부 기록 못 읽음')
      expect(names[2]).toContain('비용 부분 합계 1건 · 미보고 1건')
      expect(container.querySelector('.dtable-wrap tbody tr')?.textContent).toContain('>99.99%')
      expect(['alpha-spend', 'gamma-unreported', 'beta-free'].map((name, i) => names[i]!.includes(name))).toEqual([true, true, true])
    })
  })

  it('focuses the Keeper search with /, narrows the rows, and clears it with Escape', async () => {
    mockUsageResponses()
    render(html`<${UsageTab} subroute="usage" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })

    await waitFor(() => {
      expect(container.textContent).toContain('alpha-spend')
      expect(container.textContent).toContain('beta-free')
      expect(container.textContent).toContain('gamma-unreported')
    })

    const searchInput = container.querySelector('input[data-shortcut-search="true"][aria-label="Keeper 검색"]') as HTMLInputElement
    expect(searchInput).not.toBeNull()

    // Pressing / focuses the Keeper search input
    fireEvent.keyDown(window, { key: '/' })
    expect(document.activeElement).toBe(searchInput)

    fireEvent.change(searchInput, { target: { value: 'ALPHA' } })
    await waitFor(() => {
      expect(container.textContent).toContain('alpha-spend')
      expect(container.textContent).not.toContain('beta-free')
      expect(container.textContent).not.toContain('gamma-unreported')
    })

    // Escape clears search only when non-empty
    fireEvent.keyDown(searchInput, { key: 'Escape' })
    await waitFor(() => {
      expect(searchInput.value).toBe('')
      expect(container.textContent).toContain('beta-free')
    })
  })

  it('has neither a cost chart nor a cost column while no model reports a cost', async () => {
    const hour = Math.floor(Date.now() / 3_600_000) * 3600
    const mount = async (costUsd: number | null) => {
      mockUsageResponses({ costUsd, buckets: [{ ts_start: hour, cost: costUsd }] })
      resourceCache.clearAll()
      render(html`<${UsageTab} key=${String(costUsd)} subroute="usage" onNavigate=${vi.fn()} onInspect=${vi.fn()} />`, { container })
      await waitFor(() => {
        expect(container.querySelector('.us-charts')).not.toBeNull()
        expect(container.textContent).toContain('alpha-spend')
      })
      return {
        charts: container.querySelectorAll('.us-charts > *').length,
        columns: container.querySelectorAll('.dtable-wrap thead th').length,
      }
    }
    const paid = await mount(0.42)
    const free = await mount(null)
    expect(paid.charts - free.charts).toBe(1)
    expect(paid.columns - free.columns).toBe(1)
  })

  it('handles IME/editable/modal-safe j/k/ArrowDown/ArrowUp row selection, stale reset, and Enter / click navigation', async () => {
    mockUsageResponses()
    const onNavigate = vi.fn()
    render(html`<${UsageTab} subroute="usage" onNavigate=${onNavigate} onInspect=${vi.fn()} />`, { container })

    const keeperRows = () => Array.from(container.querySelectorAll<HTMLTableRowElement>('.dtable-wrap tbody tr'))
    await waitFor(() => {
      expect(keeperRows()).toHaveLength(3)
    })

    const searchInput = container.querySelector('input[data-shortcut-search="true"][aria-label="Keeper 검색"]') as HTMLInputElement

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
    expect(onNavigate).toHaveBeenCalledWith(keeperPath('alpha-spend', 'chat'))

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
    expect(onNavigate).toHaveBeenLastCalledWith(keeperPath('alpha-spend', 'chat'))
  })

  it('follows column sort order for j/k/ArrowDown/ArrowUp and Enter navigation', async () => {
    mockUsageResponses()
    const onNavigate = vi.fn()
    render(html`<${UsageTab} subroute="usage" onNavigate=${onNavigate} onInspect=${vi.fn()} />`, { container })

    const keeperRows = () => Array.from(container.querySelectorAll<HTMLTableRowElement>('.dtable-wrap tbody tr'))
    const rowNames = () => keeperRows().map((row) => row.querySelector('td')?.textContent?.trim() ?? '')
    const findSortButton = (label: string) =>
      Array.from(container.querySelectorAll<HTMLButtonElement>('.dtable-wrap thead button.dtable-sort-btn'))
        .find((btn) => btn.querySelector('.dtable-sort-label')?.textContent?.trim() === label) ?? null
    const selectedIndex = () => keeperRows().findIndex((row) => row.getAttribute('data-selected') === 'true')

    await waitFor(() => {
      expect(keeperRows()).toHaveLength(3)
    })

    const sortBySpend = findSortButton('비용')
    const sortByLatency = findSortButton('p95 지연')
    expect(sortBySpend).not.toBeNull()
    expect(sortByLatency).not.toBeNull()

    const initialOrder = rowNames()
    expect(initialOrder).toHaveLength(3)

    const spendHeader = sortBySpend!.closest('th')!
    const latencyHeader = sortByLatency!.closest('th')!

    // Sort by 비용 — verify both descending and ascending visual orders
    fireEvent.click(sortBySpend!)
    await waitFor(() => {
      expect(spendHeader.getAttribute('aria-sort')).toBe('descending')
    })
    const spendDescOrder = rowNames()
    expect(spendDescOrder[0]).toContain('alpha-spend')
    expect(spendDescOrder[1]).toContain('beta-free')
    expect(spendDescOrder[2]).toContain('gamma-unreported')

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
    expect(onNavigate).toHaveBeenLastCalledWith(keeperPath('alpha-spend', 'chat'))

    // Toggle 비용 to ascending
    fireEvent.click(sortBySpend!)
    await waitFor(() => {
      expect(spendHeader.getAttribute('aria-sort')).toBe('ascending')
    })
    const spendAscOrder = rowNames()
    expect(spendAscOrder[0]).toContain('gamma-unreported')
    expect(spendAscOrder[1]).toContain('beta-free')
    expect(spendAscOrder[2]).toContain('alpha-spend')

    // Selected keeper 'alpha-spend' moved from index 0 to index 2 after sort toggle
    fireEvent.keyDown(window, { key: 'k' })
    await waitFor(() => {
      expect(selectedIndex()).toBe(1)
    })
    fireEvent.keyDown(window, { key: 'ArrowUp' })
    await waitFor(() => {
      expect(selectedIndex()).toBe(0)
    })
    fireEvent.keyDown(window, { key: 'Enter' })
    expect(onNavigate).toHaveBeenLastCalledWith(keeperPath('gamma-unreported', 'chat'))

    // Sort by p95 지연 — descending (800, 650, 500)
    fireEvent.click(sortByLatency!)
    await waitFor(() => {
      expect(latencyHeader.getAttribute('aria-sort')).toBe('descending')
    })
    const latencyDescOrder = rowNames()
    expect(latencyDescOrder[0]).toContain('alpha-spend')
    expect(latencyDescOrder[1]).toContain('gamma-unreported')
    expect(latencyDescOrder[2]).toContain('beta-free')

    // Selected keeper 'gamma-unreported' is now at index 1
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
    expect(onNavigate).toHaveBeenLastCalledWith(keeperPath('beta-free', 'chat'))

    // Toggle p95 지연 to ascending (500, 650, 800)
    fireEvent.click(sortByLatency!)
    await waitFor(() => {
      expect(latencyHeader.getAttribute('aria-sort')).toBe('ascending')
    })
    const latencyAscOrder = rowNames()
    expect(latencyAscOrder[0]).toContain('beta-free')
    expect(latencyAscOrder[1]).toContain('gamma-unreported')
    expect(latencyAscOrder[2]).toContain('alpha-spend')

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
    expect(onNavigate).toHaveBeenLastCalledWith(keeperPath('gamma-unreported', 'chat'))
  })
})
