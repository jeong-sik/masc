/**
 * Usage > Keeper별: who spent the last 24 hours, from `Query.keeperCosts`.
 * The server answers no longer window than a day.
 */

import { KEEPER_COST_WINDOW_MINUTES, sampleNote, validKeeperCostWindow } from '../../lib/keeper-cost-samples'
import { formatSharePercent } from '../../lib/format-metrics'
import { html } from '../../lib/html'
import {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
} from 'react'
import { isDismissEscape } from '../../lib/keyboard'
import { listNavDelta as sharedListNavDelta } from '../../lib/list-keyboard-shortcuts'
import { graphql } from 'relay-runtime'
import type {
  UsageKeepersCostsQuery,
  UsageKeepersCostsQuery$data,
} from '../../__generated__/UsageKeepersCostsQuery.graphql'
import { fetchRelayQuery } from '../../core/relay-environment'
import { decodeFailed, type ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import {
  observedFailed,
  observedUnreported,
  observedValue,
  resourceCache,
  RETAINED_VALUE_NOTE,
  type FetchReason,
  type Observed,
} from '../../core'
import { DataTable, type DataTableColumn } from '../../components/primitives'
import { KeeperBadge } from '../../components/keeper-badge'
import { keeperPath } from '../../routes/paths'
import {
  formatCompactNumber,
  formatMs,
  formatUsd,
  toObservedNumber,
  type KeeperCostRow,
  type KeeperCostsPayload,
} from './types'

const usageKeepersCostsQuery = graphql`
  query UsageKeepersCostsQuery($windowMinutes: Int!) {
    keeperCosts(windowMinutes: $windowMinutes) {
      windowMinutes
      keepers {
        keeperName
        recordsRead
        sampleCount
        totalTokens
        totalCostUsd
        cacheHitPct
        p95LatencyMs
        tokensSamples {
          reported
          unreported
          unread
        }
        costSamples {
          reported
          unreported
          unread
        }
      }
    }
  }
`

const KEEPER_COSTS_KEY = 'runtime:keeper-costs:24h'

function keeperCostsOf(
  data: UsageKeepersCostsQuery$data['keeperCosts'] | null | undefined,
): Result<KeeperCostsPayload, ApiError> {
  if (!data || !validKeeperCostWindow(data)) {
    return err(decodeFailed('Keeper별 24시간 집계와 보고 건수를 확인할 수 없습니다.', 'invalid_keeper_costs'))
  }
  return ok({
    keepers: data.keepers.map((k) => ({
      keeper_name: k.keeperName,
      records_read: k.recordsRead,
      turns: k.sampleCount,
      total_tokens: k.totalTokens ?? null,
      total_cost_usd: k.totalCostUsd ?? null,
      cache_hit_pct: k.cacheHitPct ?? null,
      p95_latency_ms: k.p95LatencyMs ?? null,
      tokens_samples: k.tokensSamples,
      cost_samples: k.costSamples,
    })),
  })
}

export function loadKeeperCosts(reason: FetchReason): Promise<Observed<KeeperCostsPayload>> {
  return resourceCache.fetch<KeeperCostsPayload>(
    KEEPER_COSTS_KEY,
    async (signal) => {
      const res = await fetchRelayQuery<UsageKeepersCostsQuery>(
        usageKeepersCostsQuery,
        { windowMinutes: KEEPER_COST_WINDOW_MINUTES },
        { signal },
      )
      return res.ok ? keeperCostsOf(res.value.keeperCosts) : res
    },
    { ttlMs: 20_000, topics: ['keeper_costs', 'model_metrics', 'keeper_turn_complete', 'cost'], reason, retainOnRetryableError: true },
  )
}

export function readKeeperCosts(): Observed<KeeperCostsPayload> {
  return resourceCache.observe<KeeperCostsPayload>(KEEPER_COSTS_KEY).value
}

const RECORDS_UNREAD: ApiError = {
  kind: 'server',
  status: 200,
  code: 'keeper_cost_records_unread',
  message: '이 Keeper의 턴 기록을 읽지 못했습니다. 이유는 서버 로그에 있습니다.',
  retryable: true,
}

interface KeeperUsageRow {
  readonly keeper: string
  /** The sums leave out records that could not be read. */
  readonly partlyRead: boolean
  readonly coverage: readonly string[]
  readonly tokens: Observed<number>
  readonly spendUsd: Observed<number>
  readonly cacheHitPct: Observed<number>
  readonly turns: Observed<number>
  readonly p95LatencyMs: Observed<number>
}

/** Every record was read, and none of them is a turn of the last day. */
function restedAllDay(row: KeeperCostRow): boolean {
  const { tokens_samples: tokens, cost_samples: cost } = row
  return row.records_read === 'COMPLETE' && row.turns === 0
    && tokens.reported + tokens.unreported + tokens.unread + cost.reported + cost.unreported + cost.unread === 0
}

function usageRowOf(row: KeeperCostRow): KeeperUsageRow {
  const unread = row.records_read === 'FAILED' ? observedFailed<number>(RECORDS_UNREAD) : null
  function amount(metric: string, samples: KeeperCostRow['tokens_samples'], total: number | null) {
    if (unread) return unread
    if (total !== null) return observedValue(total)
    if (samples.unread > 0) {
      const note = sampleNote(samples)
      return observedFailed<number>({ ...RECORDS_UNREAD, code: 'keeper_metric_unread', message: `${metric} ${note}` })
    }
    return observedUnreported<number>()
  }
  const tokenNote = sampleNote(row.tokens_samples)
  const costNote = sampleNote(row.cost_samples)
  const reported = (value: number | null) => value === null ? observedUnreported<number>() : observedValue(value)
  return {
    keeper: row.keeper_name,
    partlyRead: row.records_read === 'PARTIAL',
    tokens: amount('토큰', row.tokens_samples, row.total_tokens),
    spendUsd: amount('비용', row.cost_samples, row.total_cost_usd),
    coverage: [tokenNote && '토큰 ' + tokenNote, costNote && '비용 ' + costNote].filter(Boolean),
    cacheHitPct: unread ?? reported(
      row.cache_hit_pct !== null && row.cache_hit_pct >= 0 && row.cache_hit_pct <= 100
        ? row.cache_hit_pct : null,
    ),
    turns: unread ?? observedValue(row.turns),
    p95LatencyMs: unread ?? toObservedNumber(row.p95_latency_ms, true),
  }
}

const COLUMNS: readonly DataTableColumn<KeeperUsageRow>[] = [
  {
    id: 'keeper',
    header: 'Keeper',
    width: '20.5rem',
    sortable: true,
    sortValue: (r) => r.keeper,
    cell: (r) => html`<${KeeperBadge} id=${r.keeper} />${r.partlyRead
      && html` <span className="ap-muted">일부 기록 못 읽음</span>`}
      ${r.coverage.map(detail => html`<div key=${detail} className="ap-muted">${detail}</div>`)}`,
  },
  {
    id: 'tokens',
    header: '토큰',
    width: '6rem',
    numeric: true,
    sortable: true,
    observed: (r) => r.tokens,
    formatValue: (v) => formatCompactNumber(Number(v)),
  },
  {
    id: 'spend',
    header: '비용',
    width: '6rem',
    numeric: true,
    sortable: true,
    observed: (r) => r.spendUsd,
    formatValue: (v) => formatUsd(Number(v)),
  },
  {
    id: 'cacheHit',
    header: '캐시 적중률',
    width: '7rem',
    numeric: true,
    sortable: true,
    observed: (r) => r.cacheHitPct,
    formatValue: (v) => formatSharePercent(Number(v)),
  },
  {
    id: 'turns',
    header: '턴',
    width: '4.5rem',
    numeric: true,
    sortable: true,
    observed: (r) => r.turns,
    formatValue: (v) => formatCompactNumber(Number(v)),
  },
  {
    id: 'p95',
    header: 'p95 지연',
    width: '6.5rem',
    numeric: true,
    sortable: true,
    observed: (r) => r.p95LatencyMs,
    formatValue: (v) => formatMs(Number(v)),
  },
]

const WITHOUT_SPEND = COLUMNS.filter((column) => column.id !== 'spend')

function listNavDelta(event: KeyboardEvent): -1 | 1 | 'enter' | null {
  const action = sharedListNavDelta(event)
  return action === 'home' || action === 'end' ? null : action
}

function KeeperTable(props: {
  readonly rows: readonly KeeperUsageRow[]
  readonly columns: readonly DataTableColumn<KeeperUsageRow>[]
  readonly onNavigate: (path: string) => void
}) {
  const { rows, columns, onNavigate } = props
  const wrapRef = useRef<HTMLDivElement>(null)
  const pendingFocusRef = useRef<string | null>(null)
  const sortedRef = useRef<readonly KeeperUsageRow[]>([])
  const onSorted = useCallback((sorted: readonly KeeperUsageRow[]) => {
    sortedRef.current = sorted
  }, [])
  const [query, setQuery] = useState('')
  const [selected, setSelected] = useState<string | null>(null)

  const wanted = query.trim().toLowerCase()
  const shown = useMemo(() => rows.filter((r) => r.keeper.toLowerCase().includes(wanted)), [rows, wanted])

  useEffect(() => {
    if (shown.length === 0) {
      sortedRef.current = []
    }
    if (selected !== null && !shown.some((r) => r.keeper === selected)) {
      setSelected(null)
      pendingFocusRef.current = null
    }
  }, [shown, selected])

  useEffect(() => {
    if (selected === null || pendingFocusRef.current !== selected) return
    const focusSelected = () => {
      const rowEl = wrapRef.current?.querySelector<HTMLTableRowElement>('tbody tr[data-selected="true"]')
      if (!rowEl) return false
      pendingFocusRef.current = null
      rowEl.scrollIntoView?.({ block: 'nearest' })
      rowEl.focus({ preventScroll: true })
      return true
    }
    if (focusSelected()) return
    const frameId = window.requestAnimationFrame(() => {
      if (pendingFocusRef.current !== selected) return
      focusSelected()
    })
    return () => window.cancelAnimationFrame(frameId)
  }, [selected])

  useEffect(() => {
    const onKeyDown = (event: KeyboardEvent) => {
      const action = listNavDelta(event)
      if (action === null || shown.length === 0) return
      const activeRows = sortedRef.current.length === shown.length ? sortedRef.current : shown
      if (action === 'enter') {
        if (selected === null) return
        if (!activeRows.some((r) => r.keeper === selected)) return
        event.preventDefault()
        onNavigate(keeperPath(selected, 'chat'))
        return
      }
      const currentIdx = selected === null ? -1 : activeRows.findIndex((r) => r.keeper === selected)
      const nextIdx = currentIdx < 0 ? 0 : Math.max(0, Math.min(activeRows.length - 1, currentIdx + action))
      const next = activeRows[nextIdx]?.keeper
      if (next === undefined) return
      event.preventDefault()
      if (next === selected) {
        const rowEl = wrapRef.current?.querySelector<HTMLTableRowElement>('tbody tr[data-selected="true"]')
        rowEl?.scrollIntoView?.({ block: 'nearest' })
        rowEl?.focus({ preventScroll: true })
        return
      }
      pendingFocusRef.current = next
      setSelected(next)
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [shown, selected, onNavigate])

  return html`
    <div style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
      <input
        type="search"
        className="ap-input"
        data-shortcut-search="true"
        aria-label="Keeper 검색"
        placeholder="Keeper 이름 검색…"
        value=${query}
        style=${{ flex: '0 1 24rem', minWidth: 0 }}
        onChange=${(event: Event) => setQuery((event.currentTarget as HTMLInputElement).value)}
        onKeyDown=${(event: ReactKeyboardEvent<HTMLInputElement>) => {
          if (isDismissEscape(event) && query !== '') {
            event.preventDefault()
            event.stopPropagation()
            setQuery('')
          }
        }}
      />
      ${wanted !== '' && html`
        <span className="mono tnum" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
          ${shown.length} / ${rows.length}
        </span>
      `}
    </div>
    <div ref=${wrapRef}>
      <${DataTable}
        data=${shown}
        columns=${columns}
        getRowId=${(r: KeeperUsageRow) => r.keeper}
        initialSort=${{ id: 'tokens', desc: true }}
        selectedRowId=${selected}
        onSortedRowsChange=${onSorted}
        onRowClick=${(r: KeeperUsageRow) => onNavigate(keeperPath(r.keeper, 'chat'))}
        virtualizeThreshold=${30}
        maxHeight=${420}
        caption="Keeper별 토큰과 비용"
        emptyLabel="찾는 이름의 Keeper가 없습니다."
      />
    </div>
  `
}

export function UsageKeepers(props: {
  readonly costs: Observed<KeeperCostsPayload>
  /** The screen shows an amount for its period, so a table without one has to say why. */
  readonly amountAbove: boolean
  readonly onNavigate: (path: string) => void
}) {
  const { costs } = props
  const rows = useMemo(
    () => costs.kind === 'value' ? costs.data.keepers.filter((row) => !restedAllDay(row)).map(usageRowOf) : [],
    [costs],
  )
  const silent = rows.filter((row) => row.spendUsd.kind === 'unreported').length
  const spendKnown = silent < rows.length
  return html`
    <section style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)', minWidth: 0 }} data-testid="usage-keepers">
      <div className="wka-h" style=${{ margin: 0, flexWrap: 'wrap' }}>
        <h2>Keeper별 · 최근 24시간</h2>
        ${silent > 0 && (spendKnown || props.amountAbove) && html`
          <span style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
            ${spendKnown ? '구독 계정처럼 비용을 알려 주지 않으면 ‘미보고’로 적습니다.' : '최근 24시간에는 비용을 아는 Keeper가 없습니다.'}
          </span>
        `}
      </div>
      ${costs.kind === 'failed' && html`
        <div className="ap-error" role="alert">Keeper별 사용량을 읽지 못했습니다: ${costs.error.message}</div>
      `}
      ${costs.kind === 'value' && costs.refreshError && html`
        <div className="wka-card dtable-absent" data-testid="usage-keepers-refresh-failed" role="status">
          ${RETAINED_VALUE_NOTE}: ${costs.refreshError.message}
        </div>
      `}
      ${costs.kind === 'loading' && html`<div className="wka-card dtable-absent">불러오는 중…</div>`}
      ${costs.kind === 'value' && rows.length === 0 && html`<div className="wka-card dtable-absent">이 동안 일한 Keeper가 없습니다.</div>`}
      ${rows.length > 0 && html`<${KeeperTable} rows=${rows} columns=${spendKnown ? COLUMNS : WITHOUT_SPEND} onNavigate=${props.onNavigate} />`}
    </section>
  `
}
