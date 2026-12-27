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
import { noticeNamesFor } from '../../core/observer-notice'
import { fetchRelayQuery } from '../../core/relay-environment'
import { err, ok, type Result } from '../../lib/result'
import { DataTable, RefreshButton, type DataTableColumn } from '../../components/primitives'
import { formatCompactNumber, formatMs, formatPercent } from './types'
import { decodeFailed } from '../../core/transport'
import './tool-quality.css'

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
    return err(decodeFailed('Query.toolQuality 응답 형식이 올바르지 않습니다.', 'invalid_tool_quality'))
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
      return err(decodeFailed(`알 수 없는 toolQuality.sampling 값: ${String(data.sampling)}`, 'invalid_tool_quality'))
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
    { ttlMs: 30_000, topics: noticeNamesFor(['tool_calls']), reason },
  )
}

/** "최근 24시간" or "최근 7일", from what the server says it read. */
export function describeToolQualitySample(payload: ToolQualityPayload): string {
  if (payload.window_hours !== null) {
    const h = payload.window_hours
    if (h > 24 && h % 24 === 0) return `최근 ${h / 24}일`
    return `최근 ${Number.isInteger(h) ? h : h.toFixed(1)}시간`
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

function BreakdownList(props: {
  readonly title: string
  readonly testId: string
  readonly rows: readonly { readonly name: string; readonly count: number; readonly successPct?: number }[]
}) {
  if (props.rows.length === 0) return null
  return html`
    <section className="wka-card tq-list" data-testid=${props.testId}>
      <h2>${props.title}</h2>
      <ul>
        ${props.rows.map((row) => html`
          <li key=${row.name}>
            <span>${row.name}</span>
            <span className="tq-list-count mono tnum">${formatCompactNumber(row.count)}회</span>
            ${row.successPct !== undefined && html`<span className=${`mono tnum${row.successPct < LOW_SUCCESS_PCT ? ' tq-low' : ''}`}>${formatPercent(row.successPct)}</span>`}
          </li>
        `)}
      </ul>
    </section>
  `
}

/** Lowest success first, as in the table of tools. */
function ratesOf(rates: readonly ToolQualityRate[]) {
  return [...rates]
    .sort((a, b) => a.success_pct - b.success_pct || b.calls - a.calls)
    .map((rate) => ({ name: rate.name, count: rate.calls, successPct: rate.success_pct }))
}

export function ToolQualityBody(props: {
  obs: Observed<ToolQualityPayload>
  win: TimeWindow
  /** The chart above draws calls. */
  chartHasCalls?: boolean
  onRetry?: () => Promise<unknown>
}) {
  const { obs, win, chartHasCalls = false, onRetry } = props
  if (obs.kind === 'loading') {
    return html`<div className="wka-card" role="status" data-testid="tool-quality-loading">도구 호출 품질 불러오는 중…</div>`
  }
  if (obs.kind === 'failed') {
    return html`
      <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', alignItems: 'flex-start' }}>
        <div className="ap-error" role="alert" data-testid="tool-quality-failed">도구 호출 품질을 읽지 못했습니다: ${obs.error.message}</div>
        ${onRetry && html`<${RefreshButton} onRefresh=${onRetry} label="다시 불러오기" />`}
      </div>
    `
  }
  if (obs.kind !== 'value') {
    return html`<div className="wka-card" role="status" data-testid="tool-quality-absent">도구 호출 품질 기록이 아직 없습니다.</div>`
  }
  const data = obs.data
  const clamped = win === '30d' && data.window_hours !== null && data.window_hours < 720
  // An empty chart above says that nothing was called; a record nobody could read is still told here. A chart with
  // calls may reach further back than this record does.
  if (data.total === 0 && data.malformed === 0) {
    return chartHasCalls
      ? html`<div className="wka-card dtable-absent" data-testid="tool-quality-none">${describeToolQualitySample(data)}에는 부른 도구가 없습니다.</div>`
      : null
  }
  return html`
    <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-3)', minWidth: 0 }} data-testid="tool-quality-body">
      <section style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', minWidth: 0 }} data-testid="tool-quality-tools">
        <div className="wka-h" style=${{ margin: 0 }}>
          <h2 data-testid="tool-quality-sample">도구별 · ${describeToolQualitySample(data)}${clamped ? ' (7일까지만 셉니다)' : ''}</h2>
          <span className="tnum" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }} data-testid="tool-quality-totals">
            ${[
              // The server reports 0.0 for an empty sample: there is no rate to show.
              data.total > 0 ? `성공률 ${formatPercent(data.success_rate)}` : null,
              data.deferred > 0 ? `보류 ${formatCompactNumber(data.deferred)}` : null,
              data.unsettled > 0 ? `결과 불명 ${formatCompactNumber(data.unsettled)}` : null,
              data.malformed > 0 ? `읽을 수 없는 기록 ${formatCompactNumber(data.malformed)}` : null,
            ].filter((part) => part !== null).join(' · ')}
          </span>
        </div>
        <${DataTable}
          data=${data.by_tool}
          columns=${TOOL_COLUMNS}
          getRowId=${(r: ToolQualityToolRow) => r.name}
          virtualizeThreshold=${30}
          maxHeight=${360}
          caption="도구별 호출 품질"
          initialSort=${{ id: 'success_pct' }}
          emptyLabel="읽은 호출이 없습니다."
        />
      </section>
      <div className="tq-lists">
        <${BreakdownList} title="실패 원인" testId="tool-quality-failures"
          rows=${data.failure_categories.map((row) => ({ name: row.category, count: row.count }))} />
        <${BreakdownList} title="Keeper별 성공률" testId="tool-quality-keepers" rows=${ratesOf(data.by_keeper)} />
        <${BreakdownList} title="모델별 성공률" testId="tool-quality-models" rows=${ratesOf(data.by_runtime)} />
      </div>
    </div>
  `
}

export function ToolQualityPanel(props: { win: TimeWindow; chartHasCalls: boolean }) {
  const { win, chartHasCalls } = props
  const epoch = sessionEpoch.value
  const obs = resourceCache.observe<ToolQualityPayload>(toolQualityCacheKey(win)).value
  useEffect(() => {
    void loadToolQuality(win, 'mount')
  }, [win, epoch])
  return html`<${ToolQualityBody} obs=${obs} win=${win} chartHasCalls=${chartHasCalls} onRetry=${() => loadToolQuality(win, 'manual')} />`
}
