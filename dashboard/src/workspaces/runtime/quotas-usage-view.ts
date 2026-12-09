/**
 * Quotas · 사용량: tokens and cost over the last 24 hours and the provider
 * usage history over the chosen window (RFC
 * quotas-says-who-works-what-is-usable-and-when-limits-free, D1·D7).
 */

import { html } from '../../lib/html'
import { useMemo } from 'react'
import type uPlot from 'uplot'
import type { Observed } from '../../core'
import { isUtilizationSpent } from '../../lib/quota-window'
import { UPlotChart, type UPlotSeriesSpec } from '../../components/primitives'
import { QuotasUsageOverview, type QuotasOverviewProps } from './quotas-overview'
import type { ProviderUsageHistoryPoint, ProviderUsageHistoryResponse } from './types'

const HISTORY_SERIES: readonly UPlotSeriesSpec[] = [
  { label: '평균 사용률 (%)', colorToken: '--info-fg', width: 2, fillAlpha: 0.14, unit: '%' },
  { label: '최대 피크 사용률 (%)', colorToken: '--warn-fg', width: 1.75, unit: '%' },
  { label: '일시 중지·소진 수', colorToken: '--err-fg', width: 1.75, dash: [4, 3] },
]

export function buildUsageHistoryChartData(
  points: readonly ProviderUsageHistoryPoint[],
): uPlot.AlignedData {
  if (points.length === 0) return [[], [], [], []]

  const byBucket = new Map<number, { sumPct: number; count: number; maxPct: number; cooldownCount: number }>()
  for (const pt of points) {
    // Bucket to hour boundaries so uPlot receives strictly increasing timestamps
    const ts = Math.floor(pt.observed_at / 3600) * 3600
    let pct: number | null = null

    const u = pt.utilization
    const exhausted = isUtilizationSpent(u) === true
    switch (u.unit) {
      case 'fraction':
        pct = Math.min(100, Math.max(0, u.value * 100))
        break
      case 'percent':
        pct = Math.min(100, Math.max(0, u.value))
        break
      case 'usd':
        if (u.limit !== null && u.limit > 0) {
          pct = Math.min(100, Math.max(0, (u.value / u.limit) * 100))
        }
        break
      case 'credit_balance':
        if (u.total !== null && u.total > 0) {
          pct = Math.min(100, Math.max(0, ((u.total - u.remaining) / u.total) * 100))
        }
        break
      case 'credit_unlimited':
      case 'credit_overage':
        break
    }

    const cur = byBucket.get(ts) ?? { sumPct: 0, count: 0, maxPct: 0, cooldownCount: 0 }
    if (pct !== null) {
      cur.sumPct += pct
      cur.count += 1
      if (pct > cur.maxPct) cur.maxPct = pct
    }
    if (exhausted) cur.cooldownCount += 1
    byBucket.set(ts, cur)
  }

  const timestamps = [...byBucket.keys()].sort((a, b) => a - b)
  const avgSeries: (number | null)[] = []
  const maxSeries: (number | null)[] = []
  const cooldownSeries: number[] = []

  for (const ts of timestamps) {
    const b = byBucket.get(ts)!
    avgSeries.push(b.count > 0 ? Number((b.sumPct / b.count).toFixed(1)) : null)
    maxSeries.push(b.count > 0 ? Number(b.maxPct.toFixed(1)) : null)
    cooldownSeries.push(b.cooldownCount)
  }

  return [timestamps, avgSeries, maxSeries, cooldownSeries]
}

export interface QuotasUsageViewProps {
  readonly overview: QuotasOverviewProps
  readonly historyObs: Observed<ProviderUsageHistoryResponse>
  /** This session may not read the usage history. */
  readonly historyAdminOnly: boolean
  readonly canManagePersonal: boolean
  readonly providerDays: number
}

export function QuotasUsageView(props: QuotasUsageViewProps) {
  const { historyObs, historyAdminOnly, canManagePersonal, providerDays } = props
  const historyState = useMemo(():
    | { kind: 'admin_only' }
    | { kind: 'loading' }
    | { kind: 'failed'; message: string }
    | { kind: 'unavailable'; reason: string }
    | { kind: 'ready'; data: uPlot.AlignedData; pointsCount: number; unreadable: number; undecodable: number; days: number } => {
    // The account section above already says who may read: the history adds no line.
    if (historyAdminOnly) return { kind: 'admin_only' }
    if (historyObs.kind === 'loading') return { kind: 'loading' }
    if (historyObs.kind === 'failed') return { kind: 'failed', message: historyObs.error.message }
    if (historyObs.kind !== 'value') return { kind: 'unavailable', reason: '히스토리 데이터 없음' }
    const raw = historyObs.data
    if (raw.state === 'unavailable') {
      return { kind: 'unavailable', reason: raw.reason }
    }
    return {
      kind: 'ready',
      data: buildUsageHistoryChartData(raw.points),
      pointsCount: raw.points.length,
      unreadable: raw.unreadable_reports,
      undecodable: raw.undecodable_points,
      days: raw.days,
    }
  }, [historyObs, historyAdminOnly])

  return html`
    <div style=${{ display: 'contents' }} data-testid="quotas-view-usage">
      <${QuotasUsageOverview} ...${props.overview} />

    <section aria-label="제공자 사용량 이력">
      ${!canManagePersonal && html`
        <div className="wka-card dtable-absent" data-testid="provider-usage-mode-notice" role="status">
          워크스페이스 구성원(Admin/Worker)만 제공자 사용량 이력을 조회할 수 있습니다.
        </div>
      `}
      ${canManagePersonal && historyState.kind === 'loading' && html`
        <div className="wka-card dtable-absent">사용량 이력 불러오는 중… (${providerDays}d)</div>
      `}
      ${canManagePersonal && historyState.kind === 'failed' && html`
        <div className="ap-error" role="alert">사용량 이력 조회 실패: ${historyState.message}</div>
      `}
      ${canManagePersonal && historyState.kind === 'unavailable' && html`
        <div
          className="wka-card"
          data-testid="provider-usage-unavailable"
          role="status"
          style=${{ borderColor: 'var(--warn-border)', background: 'var(--warn-soft)' }}
        >
          <div style=${{ fontWeight: 600, color: 'var(--warn-fg)', marginBottom: 'var(--sp-1)' }}>
            ⚠ 제공자 사용량 이력 사용 불가 (state: unavailable)
          </div>
          <div style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>
            사유: <span className="mono">${historyState.reason}</span>
          </div>
        </div>
      `}
      ${canManagePersonal && historyState.kind === 'ready' && html`
        <${UPlotChart}
          id="runtime-quotas-history"
          title=${`제공자 사용량 이력 & 일시 중지 추이 (${historyState.days}일 · ${historyState.pointsCount}포인트)`}
          subtitle=${historyState.unreadable > 0 || historyState.undecodable > 0
            ? html`<span className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--warn-fg)' }}>${[
                historyState.unreadable > 0 ? `판독 불가 보고서 ${historyState.unreadable}건` : null,
                historyState.undecodable > 0 ? `읽지 못한 포인트 ${historyState.undecodable}건 (차트에서 빠짐)` : null,
              ].filter((part) => part !== null).join(' · ')}</span>`
            : html`<span className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>days=${providerDays}</span>`}
          data=${historyState.data}
          series=${HISTORY_SERIES}
          height=${210}
          emptyLabel="선택한 기간에 기록된 제공자 사용량 이력이 없습니다."
        />
      `}
    </section>
    </div>
  `
}
