import { html } from '../../lib/html'
import { render } from '@testing-library/react'
import { afterEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache, type Observed } from '../../core'
import { makeSignedInSession } from '../../test-support/auth-session'
import {
  ToolQualityBody,
  decodeToolQualityPayload,
  describeToolQualitySample,
  loadToolQuality,
  toolQualityCacheKey,
  toolQualityWindowHours,
  type ToolQualityPayload,
} from './tool-quality'

const wire = {
  generated_at: '2026-12-11T01:00:00Z',
  sampling_mode: 'window_hours',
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
  by_model: [],
  failure_categories: [
    { category: 'web_fetch_timeout', count: 10 },
    { category: 'empty_output', count: 5 },
  ],
  hourly_trend: [],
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

describe('decodeToolQualityPayload', () => {
  it('reads the server summary', () => {
    const p = decodeToolQualityPayload(wire)
    expect(p.total).toBe(120)
    expect(p.success_rate).toBe(85)
    expect(p.window_hours).toBe(24)
    expect(p.sample_limit).toBeNull()
    expect(p.by_tool.map((t) => t.name)).toEqual(['shell_exec', 'web_fetch'])
    expect(p.by_tool[1]?.avg_ms).toBe(2100)
    expect(p.failure_categories[0]).toEqual({ category: 'web_fetch_timeout', count: 10 })
    expect(p.by_keeper[0]?.name).toBe('alpha')
  })

  it('treats missing optional counts and lists as empty', () => {
    const p = decodeToolQualityPayload({ total: 0, success: 0, failure: 0, success_rate: 0 })
    expect(p.deferred).toBe(0)
    expect(p.by_tool).toEqual([])
    expect(p.failure_categories).toEqual([])
    expect(p.window_hours).toBeNull()
    expect(p.generated_at).toBeNull()
  })

  it('rejects a summary without its totals', () => {
    expect(() => decodeToolQualityPayload({ ...wire, total: undefined })).toThrow(/total/)
  })

  it('rejects a tool row without a name', () => {
    expect(() => decodeToolQualityPayload({
      ...wire,
      by_tool: [{ calls: 1, success_pct: 100, avg_ms: 1, output_truncated_count: 0, avg_output_chars: 0 }],
    })).toThrow(/name/)
  })

  it('rejects a non-object body', () => {
    expect(() => decodeToolQualityPayload([])).toThrow()
  })
})

describe('tool quality window', () => {
  it('asks for at most the server window of 168 hours', () => {
    expect(toolQualityWindowHours('24h')).toBe(24)
    expect(toolQualityWindowHours('7d')).toBe(168)
    expect(toolQualityWindowHours('30d')).toBe(168)
    expect(toolQualityCacheKey('7d')).toBe(toolQualityCacheKey('30d'))
  })

  it('describes the sample the server read', () => {
    const p = decodeToolQualityPayload(wire)
    expect(describeToolQualitySample(p)).toBe('지난 1일')
    expect(describeToolQualitySample({ ...p, window_hours: 168 })).toBe('지난 7일')
    expect(describeToolQualitySample({ ...p, window_hours: 6 })).toBe('지난 6시간')
    expect(describeToolQualitySample({ ...p, window_hours: null, sample_limit: 5000 })).toMatch(/^최근 /)
  })
})

describe('ToolQualityBody', () => {
  it('shows totals, tools and failure causes', () => {
    const el = mount(html`<${ToolQualityBody} obs=${value(decodeToolQualityPayload(wire))} win="24h" />`)
    expect(el.querySelector('[data-testid="tool-quality-total"]')?.textContent).toContain('120')
    expect(el.querySelector('[data-testid="tool-quality-rate"]')?.textContent).toContain('85.0%')
    // Deferred and unsettled stay apart: a cancelled call is unsettled for good.
    expect(el.querySelector('[data-testid="tool-quality-deferred"]')?.textContent).toContain('2')
    expect(el.querySelector('[data-testid="tool-quality-unsettled"]')?.textContent).toContain('1')
    expect(el.querySelector('[data-testid="tool-quality-malformed"]')).toBeNull()
    expect(el.textContent).toContain('web_fetch')
    expect(el.querySelector('[data-testid="tool-quality-failures"]')?.textContent).toContain('web_fetch_timeout')
  })

  it('shows no rate when there were no calls', () => {
    const p = decodeToolQualityPayload({ total: 0, success: 0, failure: 0, success_rate: 0 })
    const el = mount(html`<${ToolQualityBody} obs=${value(p)} win="24h" />`)
    const rate = el.querySelector('[data-testid="tool-quality-rate"]')?.textContent ?? ''
    expect(rate).toContain('호출 없음')
    expect(rate).not.toContain('%')
  })

  it('offers a retry after a failed read', () => {
    let retried = 0
    const el = mount(html`<${ToolQualityBody}
      obs=${{ kind: 'failed', retryable: true, error: { kind: 'http', status: 503, message: 'x' } }}
      win="24h"
      onRetry=${() => { retried += 1; return Promise.resolve(null) }}
    />`)
    const button = Array.from(el.querySelectorAll('button')).find((b) => b.textContent?.includes('다시 읽기'))
    expect(button).toBeDefined()
    button?.click()
    expect(retried).toBe(1)
  })

  it('says the 30-day view is capped at 7 days', () => {
    const p = { ...decodeToolQualityPayload(wire), window_hours: 168 }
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
