/**
 * Tools > 호출: which tools fail, how often, and why
 *
 * Reads `Query.toolQuality` via Relay GraphQL (lib/dashboard_http_tool_quality.ml).
 * The TUI shows the same summary on its Quality · Gate · Waiting tab.
 */

import { html } from '../../lib/html'
import { useEffect } from 'react'
import { graphql } from 'relay-runtime'
import type {
  ToolQualityQuery,
  ToolQualityQuery$data,
} from '../../__generated__/ToolQualityQuery.graphql'
import {
  authSession,
  canAccessMemberWorkspace,
  resourceCache,
  sessionEpoch,
  type ApiError,
  type Observed,
  type TimeWindow,
} from '../../core'
import { fetchRelayQuery } from '../../core/relay-environment'
import { err, ok, type Result } from '../../lib/result'
import { DataTable, RefreshButton, type DataTableColumn } from '../../components/primitives'
import {
  expectOptionalNumberField,
  expectOptionalRecordArrayField,
  expectOptionalStringField,
  expectRequiredNumberField,
  expectRequiredStringField,
  expectWireRecord,
} from '../../lib/wire-decode'
import { formatCompactNumber, formatMs, formatPercent } from './types'

const CONTEXT = 'GET /api/v1/dashboard/tool-quality'

/** The server holds a window to at most 168 hours (max_window_hours). */
export const TOOL_QUALITY_MAX_WINDOW_HOURS = 168

export interface ToolQualityRate {
  readonly name: string
  readonly calls: number
  readonly success_pct: number
}

export interface ToolQualityToolRow extends ToolQualityRate {
  readonly avg_ms: number
  readonly output_truncated_count: number
  readonly avg_output_chars: number
}

export interface ToolQualityFailureCategory {
  readonly category: string
  readonly count: number
}

export interface ToolQualityPayload {
  readonly generated_at: string | null
  readonly window_hours: number | null
  readonly sample_limit: number | null
  readonly total: number
  readonly success: number
  readonly failure: number
  readonly deferred: number
  readonly unsettled: number
  readonly malformed: number
  /** 0–100. */
  readonly success_rate: number
  readonly by_tool: readonly ToolQualityToolRow[]
  readonly by_keeper: readonly ToolQualityRate[]
  readonly by_runtime: readonly ToolQualityRate[]
  readonly failure_categories: readonly ToolQualityFailureCategory[]
}

function decodeRate(rec: Record<string, unknown>, ctx: string): ToolQualityRate {
  return {
    name: expectRequiredStringField(rec, 'name', ctx),
    calls: expectRequiredNumberField(rec, 'calls', ctx),
    success_pct: expectRequiredNumberField(rec, 'success_pct', ctx),
  }
}

function decodeRates(rec: Record<string, unknown>, field: string): readonly ToolQualityRate[] {
  return expectOptionalRecordArrayField<Record<string, unknown>>(rec, field, CONTEXT)
    .map((row, i) => decodeRate(row, `${CONTEXT} ${field}[${i}]`))
}

export function decodeToolQualityPayload(raw: unknown): ToolQualityPayload {
  const rec = expectWireRecord(raw, CONTEXT)
  const by_tool = expectOptionalRecordArrayField<Record<string, unknown>>(rec, 'by_tool', CONTEXT)
    .map((row, i) => {
      const ctx = `${CONTEXT} by_tool[${i}]`
      return {
        ...decodeRate(row, ctx),
        avg_ms: expectRequiredNumberField(row, 'avg_ms', ctx),
        output_truncated_count: expectRequiredNumberField(row, 'output_truncated_count', ctx),
        avg_output_chars: expectRequiredNumberField(row, 'avg_output_chars', ctx),
      }
    })
  const failure_categories = expectOptionalRecordArrayField<Record<string, unknown>>(rec, 'failure_categories', CONTEXT)
    .map((row, i) => {
      const ctx = `${CONTEXT} failure_categories[${i}]`
      return { category: expectRequiredStringField(row, 'category', ctx), count: expectRequiredNumberField(row, 'count', ctx) }
    })
  // The server sends window_hours / sample_limit as null for the mode it did
  // not use, so null reads the same as an omitted field here.
  const nullable = (field: string) => (rec[field] === null ? null : expectOptionalNumberField(rec, field, CONTEXT))
  return {
    generated_at: rec.generated_at === null ? null : expectOptionalStringField(rec, 'generated_at', CONTEXT),
    window_hours: nullable('window_hours'),
    sample_limit: nullable('sample_limit'),
    total: expectRequiredNumberField(rec, 'total', CONTEXT),
    success: expectRequiredNumberField(rec, 'success', CONTEXT),
    failure: expectRequiredNumberField(rec, 'failure', CONTEXT),
    deferred: expectOptionalNumberField(rec, 'deferred', CONTEXT) ?? 0,
    unsettled: expectOptionalNumberField(rec, 'unsettled', CONTEXT) ?? 0,
    malformed: expectOptionalNumberField(rec, 'malformed', CONTEXT) ?? 0,
    success_rate: expectRequiredNumberField(rec, 'success_rate', CONTEXT),
    by_tool,
    by_keeper: decodeRates(rec, 'by_keeper'),
    by_runtime: decodeRates(rec, 'by_runtime'),
    failure_categories,
  }
}

/** The hours to ask for. 30d asks for the server's longest window. */
export function toolQualityWindowHours(win: TimeWindow): number {
  if (win === '24h') return 24
  return TOOL_QUALITY_MAX_WINDOW_HOURS
}

export function toolQualityCacheKey(win: TimeWindow): string {
  return `runtime:tool-quality:${toolQualityWindowHours(win)}h`
}

const toolQualityQuery = graphql`
  query ToolQualityQuery($windowHours: Float) {
    toolQuality(windowHours: $windowHours) {
      generatedAt
      sampling
      total
      success
      failure
      deferred
      unsettled
      malformed
      successRate
      byTool {
        name
        calls
        successPct
        avgMs
        outputTruncatedCount
        avgOutputChars
      }
      byKeeper {
        name
        calls
        successPct
      }
      byRuntime {
        name
        calls
        successPct
      }
      failureCategories {
        category
        count
      }
    }
  }
`

function mapToolQualityData(
  data: ToolQualityQuery$data['toolQuality'] | null | undefined,
  requestedHours: number,
): Result<ToolQualityPayload, ApiError> {
  if (
    !data
    || !Array.isArray(data.byTool)
    || !Array.isArray(data.byKeeper)
    || !Array.isArray(data.byRuntime)
    || !Array.isArray(data.failureCategories)
  ) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'invalid_tool_quality',
      message: 'Query.toolQuality 응답 형식이 올바르지 않습니다.',
      retryable: false,
    })
  }
  let window_hours: number | null
  switch (data.sampling) {
    case 'WINDOW_HOURS':
      window_hours = requestedHours
      break
    case 'RECENT_N':
      window_hours = null
      break
    default:
      return err({
        kind: 'decode',
        status: 200,
        code: 'invalid_tool_quality',
        message: `알 수 없는 toolQuality.sampling 값: ${String(data.sampling)}`,
        retryable: false,
      })
  }
  return ok({
    generated_at: data.generatedAt,
    window_hours,
    sample_limit: null,
    total: data.total,
    success: data.success,
    failure: data.failure,
    deferred: data.deferred,
    unsettled: data.unsettled,
    malformed: data.malformed,
    success_rate: data.successRate,
    by_tool: data.byTool.map((row) => ({
      name: row.name,
      calls: row.calls,
      success_pct: row.successPct,
      avg_ms: row.avgMs,
      output_truncated_count: row.outputTruncatedCount,
      avg_output_chars: row.avgOutputChars,
    })),
    by_keeper: data.byKeeper.map((row) => ({
      name: row.name,
      calls: row.calls,
      success_pct: row.successPct,
    })),
    by_runtime: data.byRuntime.map((row) => ({
      name: row.name,
      calls: row.calls,
      success_pct: row.successPct,
    })),
    failure_categories: data.failureCategories.map((row) => ({
      category: row.category,
      count: row.count,
    })),
  })
}

export function loadToolQuality(win: TimeWindow, reason: 'mount' | 'sse' | 'manual' = 'mount') {
  if (!canAccessMemberWorkspace(authSession.peek())) return Promise.resolve(null)
  const hours = toolQualityWindowHours(win)
  return resourceCache.fetch<ToolQualityPayload>(
    toolQualityCacheKey(win),
    async (signal) => {
      const res = await fetchRelayQuery<ToolQualityQuery>(
        toolQualityQuery,
        { windowHours: hours },
        { signal },
      )
      if (!res.ok) return res
      return mapToolQualityData(res.value.toolQuality, hours)
    },
    // The server keeps its own answer for 30 s; asking sooner returns the same.
    { ttlMs: 30_000, topics: ['tool_metrics', 'tools'], reason },
  )
}

/** "지난 24시간" or "지난 7일", from what the server says it read. */
export function describeToolQualitySample(payload: ToolQualityPayload): string {
  if (payload.window_hours !== null) {
    const h = payload.window_hours
    if (h >= 24 && h % 24 === 0) return `지난 ${h / 24}일`
    return `지난 ${Number.isInteger(h) ? h : h.toFixed(1)}시간`
  }
  if (payload.sample_limit !== null) return `최근 ${formatCompactNumber(payload.sample_limit)}건`
  return '표본 범위 미보고'
}

/** A success rate under this is shown in the warning colour. */
const LOW_SUCCESS_PCT = 90

const TOOL_COLUMNS: readonly DataTableColumn<ToolQualityToolRow>[] = [
  { id: 'name', header: '도구', accessor: (r) => r.name, width: '14rem' },
  { id: 'calls', header: '호출', accessor: (r) => r.calls, numeric: true, sortable: true, formatValue: (v) => formatCompactNumber(Number(v)), width: '6rem' },
  {
    id: 'success_pct',
    header: '성공률',
    accessor: (r) => r.success_pct,
    numeric: true,
    sortable: true,
    width: '6rem',
    cell: (r) => html`<span style=${r.success_pct < LOW_SUCCESS_PCT ? { color: 'var(--warn-fg)' } : undefined}>${formatPercent(r.success_pct)}</span>`,
  },
  { id: 'failures', header: '실패', accessor: (r) => Math.round(r.calls * (1 - r.success_pct / 100)), numeric: true, sortable: true, width: '5rem' },
  { id: 'avg_ms', header: '평균 시간', accessor: (r) => r.avg_ms, numeric: true, sortable: true, formatValue: (v) => formatMs(Number(v)), width: '6rem' },
  { id: 'truncated', header: '잘린 출력', accessor: (r) => r.output_truncated_count, numeric: true, sortable: true, width: '6rem' },
]

const rateColumns = (name: string): readonly DataTableColumn<ToolQualityRate>[] => [
  { id: 'name', header: name, accessor: (r) => r.name, width: '12rem' },
  { id: 'calls', header: '호출', accessor: (r) => r.calls, numeric: true, sortable: true, formatValue: (v) => formatCompactNumber(Number(v)), width: '6rem' },
  { id: 'success_pct', header: '성공률', accessor: (r) => r.success_pct, numeric: true, sortable: true, formatValue: (v) => formatPercent(Number(v)), width: '6rem' },
]
const KEEPER_COLUMNS = rateColumns('Keeper')
const RUNTIME_COLUMNS = rateColumns('런타임')

const TOP_FAILURE_CATEGORIES = 8

function Kpi(props: { label: string; value: string; testId: string; tone?: 'warn' }) {
  return html`
    <div className="wka-card" data-testid=${props.testId} style=${{ minWidth: '8rem', padding: 'var(--sp-2)' }}>
      <div style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>${props.label}</div>
      <div className="mono tnum" style=${{ fontSize: 'var(--fs-16)', color: props.tone === 'warn' ? 'var(--warn-fg)' : 'var(--fg-1)' }}>${props.value}</div>
    </div>
  `
}

export function ToolQualityBody(props: {
  obs: Observed<ToolQualityPayload>
  win: TimeWindow
  onRetry?: () => Promise<unknown>
}) {
  const { obs, win, onRetry } = props
  if (obs.kind === 'loading') {
    return html`<div className="wka-card" role="status" data-testid="tool-quality-loading">도구 호출 품질 불러오는 중…</div>`
  }
  if (obs.kind === 'failed') {
    return html`
      <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', alignItems: 'flex-start' }}>
        <div className="ap-error" role="alert" data-testid="tool-quality-failed">도구 호출 품질을 읽지 못했습니다: ${obs.error.message}</div>
        ${onRetry && html`<${RefreshButton} onRefresh=${onRetry} label="다시 읽기" />`}
      </div>
    `
  }
  if (obs.kind !== 'value') {
    return html`<div className="wka-card" role="status" data-testid="tool-quality-absent">도구 호출 품질 기록이 아직 없습니다.</div>`
  }
  const data = obs.data
  const sample = describeToolQualitySample(data)
  const clamped = win === '30d' && data.window_hours !== null && data.window_hours < 720
  const categories = data.failure_categories.slice(0, TOP_FAILURE_CATEGORIES)
  // The server reports 0.0 for an empty sample: there is no rate to show.
  const hasCalls = data.total > 0
  return html`
    <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', minWidth: 0 }} data-testid="tool-quality-body">
      <div style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }} data-testid="tool-quality-sample">
        ${sample} 도구 호출 기준${clamped ? ' (서버가 7일까지만 집계합니다)' : ''}${obs.stale ? ' · 새로 읽는 중' : ''}
      </div>
      <div style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-2)' }}>
        <${Kpi} testId="tool-quality-total" label="호출" value=${formatCompactNumber(data.total)} />
        <${Kpi} testId="tool-quality-rate" label="성공률" value=${hasCalls ? formatPercent(data.success_rate) : '호출 없음'} tone=${hasCalls && data.success_rate < LOW_SUCCESS_PCT ? 'warn' : undefined} />
        <${Kpi} testId="tool-quality-failure" label="실패" value=${formatCompactNumber(data.failure)} tone=${data.failure > 0 ? 'warn' : undefined} />
        ${data.deferred > 0 && html`<${Kpi} testId="tool-quality-deferred" label="보류" value=${formatCompactNumber(data.deferred)} />`}
        ${data.unsettled > 0 && html`<${Kpi} testId="tool-quality-unsettled" label="결과 불명" value=${formatCompactNumber(data.unsettled)} />`}
        ${data.malformed > 0 && html`<${Kpi} testId="tool-quality-malformed" label="읽을 수 없는 기록" value=${formatCompactNumber(data.malformed)} tone="warn" />`}
      </div>
      <${DataTable}
        data=${data.by_tool}
        columns=${TOOL_COLUMNS}
        getRowId=${(r: ToolQualityToolRow) => r.name}
        virtualizeThreshold=${30}
        maxHeight=${360}
        caption="도구별 호출 품질"
        initialSort=${{ id: 'success_pct' }}
        emptyLabel="이 기간에 도구 호출이 없습니다."
      />
      ${categories.length > 0 && html`
        <section className="wka-card" data-testid="tool-quality-failures" aria-label="실패 원인">
          <h3 style=${{ fontSize: 'var(--fs-13)', margin: 0 }}>실패 원인 상위 ${categories.length}개</h3>
          <ul style=${{ margin: 'var(--sp-1) 0 0', paddingLeft: 'var(--sp-3)' }}>
            ${categories.map((c) => html`
              <li key=${c.category} className="mono" style=${{ fontSize: 'var(--fs-12)' }}>
                ${c.category} <span className="tnum" style=${{ color: 'var(--fg-3)' }}>${formatCompactNumber(c.count)}회</span>
              </li>
            `)}
          </ul>
        </section>
      `}
      <div style=${{ display: 'flex', flexWrap: 'wrap', gap: 'var(--sp-2)' }}>
        <div style=${{ flex: '1 1 18rem', minWidth: 0 }}>
          <${DataTable}
            data=${data.by_keeper}
            columns=${KEEPER_COLUMNS}
            getRowId=${(r: ToolQualityRate) => r.name}
            maxHeight=${240}
            caption="Keeper별 성공률"
            initialSort=${{ id: 'success_pct' }}
            emptyLabel="Keeper 기록 없음"
          />
        </div>
        <div style=${{ flex: '1 1 18rem', minWidth: 0 }}>
          <${DataTable}
            data=${data.by_runtime}
            columns=${RUNTIME_COLUMNS}
            getRowId=${(r: ToolQualityRate) => r.name}
            maxHeight=${240}
            caption="런타임별 성공률"
            initialSort=${{ id: 'success_pct' }}
            emptyLabel="런타임 기록 없음"
          />
        </div>
      </div>
    </div>
  `
}

export function ToolQualityPanel(props: { win: TimeWindow }) {
  const { win } = props
  const epoch = sessionEpoch.value
  const obs = resourceCache.observe<ToolQualityPayload>(toolQualityCacheKey(win)).value
  useEffect(() => {
    void loadToolQuality(win, 'mount')
  }, [win, epoch])
  return html`<${ToolQualityBody} obs=${obs} win=${win} onRetry=${() => loadToolQuality(win, 'manual')} />`
}
