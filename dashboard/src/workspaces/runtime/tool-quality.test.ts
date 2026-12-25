import { html } from '../../lib/html'
import { render } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache, type Observed } from '../../core'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  ToolQualityBody,
  describeToolQualitySample,
  loadToolQuality,
  toolQualityCacheKey,
  toolQualityWindowHours,
  type ToolQualityPayload,
} from './tool-quality'

const payload: ToolQualityPayload = {
  generated_at: '2026-12-11T01:00:00Z',
  sample_limit: null,
  window_hours: 24,
  total: 120,
  success: 102,
  failure: 15,
  deferred: 2,
  unsettled: 1,
  malformed: 0,
  success_rate: 85,
  by_tool: [
    { name: 'shell_exec', calls: 80, success_pct: 97.5, avg_ms: 420, output_truncated_count: 3, avg_output_chars: 1800 },
    { name: 'web_fetch', calls: 40, success_pct: 60, avg_ms: 2100, output_truncated_count: 0, avg_output_chars: 900 },
  ],
  by_keeper: [{ name: 'alpha', calls: 120, success_pct: 85 }],
  by_runtime: [{ name: 'codex', calls: 120, success_pct: 85 }],
  failure_categories: [
    { category: 'web_fetch_timeout', count: 10 },
    { category: 'empty_output', count: 5 },
  ],
}

let container: HTMLDivElement | null = null
function mount(vnode: unknown): HTMLDivElement {
  container = document.createElement('div')
  document.body.appendChild(container)
  render(vnode as Parameters<typeof render>[0], { container })
  return container
}
afterEach(() => {
  if (container) {
    render(null, { container })
    container.remove()
    container = null
  }
  resourceCache.clearAll()
  resetAuthStateForTests()
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

const value = (data: ToolQualityPayload): Observed<ToolQualityPayload> => ({
  kind: 'value', data, stale: false, updatedAt: Date.now(),
})

describe('tool quality window', () => {
  it('asks for at most the server window of 168 hours', () => {
    expect(toolQualityWindowHours('24h')).toBe(24)
    expect(toolQualityWindowHours('7d')).toBe(168)
    expect(toolQualityWindowHours('30d')).toBe(168)
    expect(toolQualityCacheKey('7d')).toBe(toolQualityCacheKey('30d'))
  })

  it('describes the sample the server read', () => {
    expect(describeToolQualitySample(payload)).toBe('최근 24시간')
    expect(describeToolQualitySample({ ...payload, window_hours: 168 })).toBe('최근 7일')
    expect(describeToolQualitySample({ ...payload, window_hours: 6 })).toBe('최근 6시간')
    expect(describeToolQualitySample({ ...payload, window_hours: null, sample_limit: 5000 })).toMatch(/^최근 /)
  })
})

describe('ToolQualityBody', () => {
  it('shows totals, tools and failure causes', () => {
    const el = mount(html`<${ToolQualityBody} obs=${value(payload)} win="24h" />`)
    // Deferred and unsettled stay apart: a cancelled call is unsettled for good.
    const totals = el.querySelector('[data-testid="tool-quality-totals"]')?.textContent?.match(/\d+(\.\d+)?/g)
    expect(totals).toEqual(['85.0', '2', '1'])
    expect(el.textContent).toContain('web_fetch')
    expect(el.querySelector('[data-testid="tool-quality-failures"]')?.textContent).toContain('web_fetch_timeout')
  })

  it('leaves an empty window to the chart, but tells of records it could not read', () => {
    const none = {
      ...payload, total: 0, success: 0, failure: 0, deferred: 0, unsettled: 0, success_rate: 0,
      by_tool: [], by_keeper: [], by_runtime: [], failure_categories: [],
    }
    const empty = mount(html`<${ToolQualityBody} obs=${value(none)} win="24h" />`)
    expect(empty.childElementCount).toBe(0)
    render(null, { container: empty })
    empty.remove()

    // The chart reads 30 days and this record 7: calls before that leave it empty under a chart that is not.
    const earlier = mount(html`<${ToolQualityBody} obs=${value({ ...none, window_hours: 168 })} win="30d" chartHasCalls=${true} />`)
    expect(earlier.querySelector('[data-testid="tool-quality-none"]')).not.toBeNull()
    render(null, { container: earlier })
    earlier.remove()

    const el = mount(html`<${ToolQualityBody} obs=${value({ ...none, malformed: 3 })} win="24h" />`)
    // 0.0% of nothing is not a success rate.
    expect(el.querySelector('[data-testid="tool-quality-totals"]')?.textContent?.match(/\d+/g)).toEqual(['3'])
  })

  it('offers a retry after a failed read', () => {
    let retried = 0
    const el = mount(html`<${ToolQualityBody}
      obs=${{ kind: 'failed', retryable: true, error: { kind: 'http', status: 503, message: 'x' } }}
      win="24h"
      onRetry=${() => { retried += 1; return Promise.resolve(null) }}
    />`)
    const button = Array.from(el.querySelectorAll('button')).find((b) => b.textContent?.includes('다시 불러오기'))
    expect(button).toBeDefined()
    button?.click()
    expect(retried).toBe(1)
  })

  it('says the 30-day view is capped at 7 days', () => {
    const p = { ...payload, window_hours: 168 }
    const el = mount(html`<${ToolQualityBody} obs=${value(p)} win="30d" />`)
    expect(el.querySelector('[data-testid="tool-quality-sample"]')?.textContent).toContain('7일까지만')
  })

  it('shows loading, failure and empty states', () => {
    const loading = mount(html`<${ToolQualityBody} obs=${{ kind: 'loading' }} win="24h" />`)
    expect(loading.querySelector('[data-testid="tool-quality-loading"]')).not.toBeNull()
    render(null, { container: loading })
    loading.remove()

    const failed = mount(html`<${ToolQualityBody}
      obs=${{ kind: 'failed', retryable: true, error: { kind: 'http', status: 503, message: '도구 호출 기록을 읽을 수 없음' } }}
      win="24h"
    />`)
    expect(failed.querySelector('[role="alert"]')?.textContent).toContain('도구 호출 기록을 읽을 수 없음')
    render(null, { container: failed })
    failed.remove()

    const absent = mount(html`<${ToolQualityBody} obs=${{ kind: 'absent' }} win="24h" />`)
    expect(absent.querySelector('[data-testid="tool-quality-absent"]')).not.toBeNull()
  })
})

describe('loadToolQuality (GraphQL Query.toolQuality)', () => {
  it('reads Query.toolQuality via Relay GET /graphql and preserves requested windowHours', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    const seen: string[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      seen.push(url)
      return new Response(JSON.stringify({
        data: {
          toolQuality: {
            generatedAt: '2026-12-11T01:00:00Z',
            sampling: 'WINDOW_HOURS',
            total: 120,
            success: 102,
            failure: 15,
            deferred: 2,
            unsettled: 1,
            malformed: 0,
            successRate: 85,
            byTool: [
              { name: 'shell_exec', calls: 80, successPct: 97.5, avgMs: 420, outputTruncatedCount: 3, avgOutputChars: 1800 },
            ],
            byKeeper: [{ name: 'alpha', calls: 120, successPct: 85 }],
            byRuntime: [{ name: 'codex', calls: 120, successPct: 85 }],
            failureCategories: [{ category: 'web_fetch_timeout', count: 10 }],
          },
        },
      }), { status: 200, headers: { 'Content-Type': 'application/json' } })
    }))

    const obs = await loadToolQuality('7d', 'manual')
    expect(obs?.kind).toBe('value')
    if (obs?.kind !== 'value') return
    expect(obs.data.window_hours).toBe(168)
    expect(obs.data.total).toBe(120)
    expect(obs.data.by_tool[0]?.avg_ms).toBe(420)
    expect(seen).toHaveLength(1)
    const parsed = new URL(seen[0]!, 'http://localhost')
    expect(parsed.pathname).toBe('/graphql')
    expect(parsed.searchParams.get('operationName')).toBe('ToolQualityQuery')
    expect(JSON.parse(parsed.searchParams.get('variables') ?? '{}')).toEqual({ windowHours: 168 })
  })
})
