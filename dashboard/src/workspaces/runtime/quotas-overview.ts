/**
 * The parts of Quotas's three tabs (RFC
 * quotas-says-who-works-what-is-usable-and-when-limits-free, D1):
 * - QuotasNowOverview (지금): work readiness from the Keeper and runtime
 *   standings, and the live requests in each admission slot pool.
 * - QuotasLimitsOverview (한도): quota availability grouped by provider pool.
 *   Official client logins of many accounts fold into one row without raw
 *   connection hashes, each account keeps its 5h/7d and credit windows
 *   together so a spent account never looks available, and a row opens the
 *   account drawer.
 * - QuotasUsageOverview (사용량): observed 24h tokens per turn, the 7-day
 *   concurrent Keeper capacity, and the 24h hourly token chart with
 *   per-runtime turns (quotas-tokens.ts).
 */

import { html } from '../../lib/html'
import { useMemo, useState } from 'react'
import { DataTable, type DataTableColumn } from '../../components/primitives/data-table'
import { formatTimestampKo } from '../../lib/format-time'
import type { WorkspaceInspectPayload } from '../types'
import { formatLocalReleaseTime, formatReleaseSummary, quotaRestCauseMeta } from './quota-rest-groups'
import type { EnrichedQuotaScope, RuntimeMetrics24hSnapshot } from './quota-scope-view'
import {
  computeSevenDayCapacity,
  computeTurnEconomics,
  type CalibrationSource,
  type CapacityPosture,
  type SevenDayKeeperCapacity,
  type TurnEconomics,
} from './quotas-capacity-model'
import {
  buildProviderPoolView,
  computeFleetReadiness,
  formatRemainingPct,
  humanRuntimeLabel,
  poolState,
  poolView,
  RUNTIME_STANDINGS,
  runtimeStanding,
  standingCount,
  type AccountQuotaRow,
  type AccountWindowChip,
  type FleetReadinessSummary,
  type PoolRow,
  type ProviderPoolQuotaView,
  type ProviderPoolRow,
  type ReadinessVerdict,
  type RuntimeStanding,
  type StandingSegment,
  type StandingSplit,
} from './quotas-overview-model'
import { readNotice, Section, TableToggle, type OverviewRead } from './quotas-overview-parts'
import { TokensSection } from './quotas-tokens'
import { runtimeLivenessBlock } from './runtime-liveness'
import {
  formatCompactNumber,
  type KeeperCostsPayload,
  type ProviderUsageHistoryResponse,
  type RuntimeResolution,
  type RuntimeResolvedPayload,
  type SetupAccountEmail,
} from './types'
import './quotas-overview.css'
import './quotas-pool-rows.css'

export interface QuotasOverviewProps {
  readonly resolved: OverviewRead<RuntimeResolvedPayload>
  readonly accounts: OverviewRead<readonly EnrichedQuotaScope[]>
  readonly accountEmails?: ReadonlyMap<string, SetupAccountEmail>
  readonly history?: ProviderUsageHistoryResponse | null
  readonly metrics: OverviewRead<RuntimeMetrics24hSnapshot>
  readonly keeperCosts?: KeeperCostsPayload | null
  readonly keeperCostsError?: string | null
  readonly nowUnix: number
  readonly onInspect: (payload: WorkspaceInspectPayload) => void
}

const STANDING_LABEL: Record<RuntimeStanding, string> = {
  usable: '쓸 수 있음',
  resting: '쉼',
  rate_limited: '속도 제한',
  credential_refused: '인증 거부',
  no_key: '키 없음',
}

const VERDICT_META: Record<ReadinessVerdict, { readonly label: string; readonly cls: string }> = {
  ready: { label: '작업 가능', cls: 'qo-pill-ok' },
  degraded: { label: '일부 대기', cls: 'qo-pill-warn' },
  blocked: { label: '작업 불가', cls: 'qo-pill-err' },
  empty: { label: '런타임 없음', cls: 'qo-pill-idle' },
}

const POSTURE_META: Record<CapacityPosture, { readonly label: string; readonly cls: string }> = {
  comfortable: { label: '여유', cls: 'qo-pill-ok' },
  tight: { label: '빡빡함', cls: 'qo-pill-warn' },
  over_pace: { label: '과소진 주의', cls: 'qo-pill-err' },
  turns_only: { label: '턴 예산', cls: 'qo-pill-idle' },
}

const CALIBRATION_LABEL: Record<CalibrationSource, string> = {
  bucket_overlap: '시간 버킷 실측',
  history_delta: '이력 증분 실측',
  elapsed_burn: '경과 소진율',
  unmetered: '비제한·로컬',
  credit_spend: '잔액 소비율',
  exhausted: '현재 전체 소진',
  uncalibrated: '표본 대기',
}

const EMPTY_EMAILS: ReadonlyMap<string, SetupAccountEmail> = new Map()
const EMPTY_TITLES: ReadonlyMap<string, string> = new Map()
const METER_ERR_PCT = 15
const METER_WARN_PCT = 50
const MIN_VISIBLE_CELL_PCT = 8
const UNMETERED_TABLE_SORT_SENTINEL = 101

function meterToneClass(pct: number, usable: boolean): string {
  if (!usable || pct < METER_ERR_PCT) return 'qo-meter-err'
  if (pct < METER_WARN_PCT) return 'qo-meter-warn'
  return 'qo-meter-ok'
}

function pillClassForAccount(acc: AccountQuotaRow): string {
  if (!acc.isUsable) return 'qo-pill-err'
  if (acc.effectiveRemainingPct !== null) {
    if (acc.effectiveRemainingPct < METER_ERR_PCT) return 'qo-pill-err'
    if (acc.effectiveRemainingPct < METER_WARN_PCT) return 'qo-pill-warn'
    return 'qo-pill-ok'
  }
  if (acc.status === 'credit' || acc.status === 'reset_ready') return 'qo-pill-info'
  return 'qo-pill-ok'
}

function pillClassForPool(pool: ProviderPoolRow): string {
  if (pool.totalCount === 1) return pillClassForAccount(pool.accounts[0]!)
  switch (pool.status) {
    case 'exhausted':
      return 'qo-pill-err'
    case 'partial':
      return 'qo-pill-warn'
    case 'usable':
      return 'qo-pill-ok'
  }
}

// ── 상단 요약 1: 지금 작업 가능 상태 ──

function standingDetail(rt: RuntimeResolution, standing: RuntimeStanding, nowUnix: number): string {
  switch (standing) {
    case 'usable':
      return `${rt.provider_id} · ${rt.model}`
    case 'resting': {
      if (rt.quota_rest === null) return ''
      const release = formatReleaseSummary(rt.quota_rest.until, rt.quota_rest.reset_stated, nowUnix)
      const cause = quotaRestCauseMeta(rt.quota_rest.cause).label
      const estimated = release.isEstimated ? ' (추정)' : ''
      return release.localTime === null
        ? `${cause} · ${release.countdown}${estimated}`
        : `${cause} · ${release.countdown} · ${release.localTime}${estimated}`
    }
    case 'rate_limited': {
      const block = runtimeLivenessBlock(rt, nowUnix)
      if (block?.kind !== 'rate_limited' || block.resetsAt === null) return '풀리는 시각을 알려 주지 않았어요'
      return `${formatReleaseSummary(block.resetsAt, true, nowUnix).countdown} 풀려요`
    }
    case 'credential_refused': {
      const block = runtimeLivenessBlock(rt, nowUnix)
      return block?.kind === 'credential_refused' ? `${formatTimestampKo(block.since)}부터 거부` : '제공사가 키를 거부했어요'
    }
    case 'no_key':
      return rt.credential_state === 'unconfigured' ? '자격 증명을 설정하지 않았어요' : '자격 증명이 없어요'
  }
}

function openStandingDrawer(
  props: QuotasOverviewProps,
  runtimes: readonly RuntimeResolution[],
  population: string,
  segment: StandingSegment,
): void {
  const byId = new Map(runtimes.map((rt) => [rt.id, rt]))
  const nowUnix = props.nowUnix
  props.onInspect({
    title: `${STANDING_LABEL[segment.standing]} · 런타임 ${segment.runtimeIds.length}개`,
    subtitle: population,
    kind: 'runtime_standing',
    data: { standing: segment.standing, runtime_ids: segment.runtimeIds },
    render: () => html`
      <ul className="qo-drawer-list" data-testid="qo-standing-drawer">
        ${segment.runtimeIds.map((id) => {
          const rt = byId.get(id)
          return html`
            <li key=${id}>
              <span className="mono">${id}</span>
              ${rt !== undefined && html`<span className="qo-drawer-detail">${standingDetail(rt, segment.standing, nowUnix)}</span>`}
            </li>
          `
        })}
      </ul>
    `,
  })
}

function CompactStandingRow(props: {
  readonly label: string
  readonly population: 'keeper' | 'all'
  readonly split: StandingSplit
  readonly onOpen: (segment: StandingSegment) => void
}) {
  const usable = standingCount(props.split, 'usable')
  const others = props.split.segments.filter((s) => s.standing !== 'usable' && s.runtimeIds.length > 0)
  return html`
    <div className="qo-standing-compact" data-testid=${`qo-standing-${props.population}`}>
      <div className="qo-standing-top">
        <span className="qo-standing-label">${props.label}</span>
        <span className="qo-standing-count mono tnum">${usable} / ${props.split.total}</span>
      </div>
      <div className="qo-stack" role="group" aria-label=${props.label}>
        ${props.split.total === 0
          ? html`<span className="qo-stack-empty"></span>`
          : props.split.segments.filter((s) => s.runtimeIds.length > 0).map((segment) => html`
              <button
                type="button"
                key=${segment.standing}
                className=${`qo-seg qo-seg-${segment.standing}`}
                style=${{ flexGrow: segment.runtimeIds.length }}
                title=${`${STANDING_LABEL[segment.standing]} ${segment.runtimeIds.length}개`}
                aria-label=${`${STANDING_LABEL[segment.standing]} ${segment.runtimeIds.length}개, 목록 열기`}
                data-testid=${`qo-seg-${props.population}-${segment.standing}`}
                onClick=${() => props.onOpen(segment)}
              ></button>
            `)}
      </div>
      ${others.length > 0 && html`
        <div className="qo-standing-rest">
          ${others.map((segment) => html`
            <button type="button" key=${segment.standing} className="qo-key" onClick=${() => props.onOpen(segment)}>
              <i className=${`qo-swatch qo-seg-${segment.standing}`} aria-hidden="true"></i>
              ${STANDING_LABEL[segment.standing]} <span className="mono tnum">${segment.runtimeIds.length}</span>
            </button>
          `)}
        </div>
      `}
    </div>
  `
}

function standingColumns(keeperIds: ReadonlySet<string>, nowUnix: number): readonly DataTableColumn<RuntimeResolution>[] {
  const order = (rt: RuntimeResolution) => RUNTIME_STANDINGS.indexOf(runtimeStanding(rt, nowUnix))
  return [
    { id: 'runtime', header: '런타임', accessor: (rt) => rt.id, sortable: true },
    {
      id: 'standing',
      header: '상태',
      accessor: (rt) => STANDING_LABEL[runtimeStanding(rt, nowUnix)],
      sortable: true,
      sortValue: order,
    },
    { id: 'detail', header: '자세히', accessor: (rt) => standingDetail(rt, runtimeStanding(rt, nowUnix), nowUnix) },
    { id: 'keeper', header: 'Keeper', accessor: (rt) => (keeperIds.has(rt.id) ? '씀' : ''), sortable: true },
  ]
}

function ReadinessCard(props: {
  readonly overviewProps: QuotasOverviewProps
  readonly readiness: FleetReadinessSummary | null
  readonly poolViewData: ProviderPoolQuotaView | null
  readonly tableOpen: boolean
  readonly onToggleTable: () => void
}) {
  const read = props.overviewProps.resolved
  if (read.kind !== 'ready' || props.readiness === null) {
    return html`
      <article className="qo-card" data-testid="qo-standings" aria-label="지금 작업 가능 상태">
        <div className="qo-card-head">
          <span className="qo-card-kicker">지금 작업 가능 상태</span>
        </div>
        ${read.kind !== 'ready' ? readNotice(read) : null}
      </article>
    `
  }
  const { readiness, poolViewData } = props
  const runtimes = read.data.runtimes
  const meta = VERDICT_META[readiness.verdict]
  const usableAll = standingCount(readiness.allSplit, 'usable')

  const headline =
    readiness.totalKeepers > 0
      ? html`Keeper <span className="mono tnum">${readiness.runnableKeepers.length}/${readiness.totalKeepers}</span> 가동`
      : html`런타임 <span className="mono tnum">${usableAll}/${readiness.allSplit.total}</span> 가용`

  const statusNotes: string[] = []
  if (readiness.blockedKeepers.length > 0) {
    const rec = readiness.soonestBlockedRecoveryAt !== null
      ? ` (복구 ${formatReleaseSummary(readiness.soonestBlockedRecoveryAt, true, props.overviewProps.nowUnix).countdown})`
      : ''
    statusNotes.push(`막힌 Keeper ${readiness.blockedKeepers.length}기${rec}`)
  }
  if (readiness.unassignedKeepers.length > 0) {
    statusNotes.push(`배정 미해소 ${readiness.unassignedKeepers.length}기`)
  }
  const blockedText =
    statusNotes.length > 0
      ? statusNotes.join(' · ')
      : readiness.verdict === 'empty'
        ? '등록된 런타임이 없어요'
        : readiness.verdict === 'blocked'
          ? '가용 런타임이 없어 대기 중이에요'
          // A failed accounts read is a ✕ in the pool slot, not a line that
          // leaves the pools out (D11); the limits tab says why it failed.
          : props.overviewProps.accounts.kind === 'failed'
            ? '제공사 풀 ✕ 읽기 실패'
          : poolViewData !== null && poolViewData.totalPoolCount > 0
            ? `제공사 풀 ${poolViewData.usablePoolCount}/${poolViewData.totalPoolCount} 가용`
            : readiness.totalKeepers > 0
              ? '모든 배정 Keeper 즉시 실행 가능'
              : '즉시 호출 가능한 런타임 있음'

  return html`
    <article className="qo-card" data-testid="qo-standings" aria-label="지금 작업 가능 상태">
      <div className="qo-card-head">
        <span className="qo-card-kicker">지금 작업 가능 상태</span>
        <div className="qo-card-head-right">
          <span className=${`qo-pill ${meta.cls}`}>${meta.label}</span>
          <${TableToggle} open=${props.tableOpen} onToggle=${props.onToggleTable} testId="qo-standings-table-toggle" />
        </div>
      </div>
      <div className="qo-card-value">${headline}</div>
      <p className="qo-card-sub">${blockedText}</p>
      <div className="qo-standing-group">
        <${CompactStandingRow}
          label="Keeper 런타임"
          population="keeper"
          split=${readiness.keeperSplit}
          onOpen=${(segment: StandingSegment) => openStandingDrawer(props.overviewProps, runtimes, 'Keeper 가 쓰는 런타임', segment)}
        />
        <${CompactStandingRow}
          label="전체 런타임"
          population="all"
          split=${readiness.allSplit}
          onOpen=${(segment: StandingSegment) => openStandingDrawer(props.overviewProps, runtimes, '전체 런타임', segment)}
        />
      </div>
    </article>
  `
}

// ── 상단 요약 2: 1턴 평균 토큰 소모 ──

function TurnEconomicsCard(props: {
  readonly metricsRead: OverviewRead<RuntimeMetrics24hSnapshot>
  readonly economics: TurnEconomics
  readonly keeperCostsError?: string | null
}) {
  const { metricsRead, economics } = props
  // Single-line admin notice rule: LimitsSection owns the sole admin-only notice.
  if (metricsRead.kind === 'admin_only') return null
  if (metricsRead.kind !== 'ready') {
    return html`
      <article className="qo-card" data-testid="qo-turn-economics" aria-label="1턴 평균 토큰 소모">
        <div className="qo-card-head">
          <span className="qo-card-kicker">1턴 평균 토큰 · 24h</span>
        </div>
        ${readNotice(metricsRead)}
      </article>
    `
  }
  if (economics.kind === 'unavailable') {
    return html`
      <article className="qo-card" data-testid="qo-turn-economics" aria-label="1턴 평균 토큰 소모">
        <div className="qo-card-head">
          <span className="qo-card-kicker">1턴 평균 토큰 · 24h</span>
        </div>
        <p className="qo-note">${economics.reason}</p>
      </article>
    `
  }
  if (economics.kind === 'no_turns') {
    return html`
      <article className="qo-card" data-testid="qo-turn-economics" aria-label="1턴 평균 토큰 소모">
        <div className="qo-card-head">
          <span className="qo-card-kicker">1턴 평균 토큰 · 24h</span>
        </div>
        <div className="qo-card-value mono tnum">—</div>
        <p className="qo-card-sub">최근 24시간 실행된 턴이 없어요.</p>
      </article>
    `
  }

  const cacheVal = economics.avgCacheReadPerTurn ?? 0
  const freshVal = economics.avgFreshInputPerTurn ?? 0
  const unsplitVal = economics.avgUnsplitInputPerTurn ?? 0
  const inputTotal = cacheVal + freshVal + unsplitVal
  const turnsPerHour = economics.windowHours > 0 ? economics.turns / economics.windowHours : 0
  return html`
    <article className="qo-card" data-testid="qo-turn-economics" aria-label="1턴 평균 토큰 소모">
      <div className="qo-card-head">
        <span className="qo-card-kicker">1턴 평균 토큰 · ${Math.round(economics.windowHours)}h</span>
        ${economics.cacheHitPct !== null && html`
          <span className="qo-pill qo-pill-info mono tnum">캐시 ${Math.round(economics.cacheHitPct)}%</span>
        `}
      </div>
      <div className="qo-card-value mono tnum">
        ${economics.avgTotalPerTurn !== null ? `${formatCompactNumber(economics.avgTotalPerTurn)}/턴` : '토큰 미보고'}
      </div>
      ${inputTotal > 0 && html`
        <div className="qo-mini-stack" aria-hidden="true">
          ${cacheVal > 0 && html`<span className="qo-part-cache" style=${{ flexGrow: cacheVal }}></span>`}
          ${freshVal > 0 && html`<span className="qo-part-fresh" style=${{ flexGrow: freshVal }}></span>`}
          ${unsplitVal > 0 && html`<span className="qo-part-unsplit-fill" style=${{ flexGrow: unsplitVal }}></span>`}
        </div>
      `}
      <dl className="qo-kv-row mono tnum">
        <div>
          <dt><i className="qo-swatch qo-part-fresh" aria-hidden="true"></i>새 입력</dt>
          <dd>${economics.avgFreshInputPerTurn !== null ? formatCompactNumber(economics.avgFreshInputPerTurn) : '—'}</dd>
        </div>
        <div>
          <dt><i className="qo-swatch qo-part-cache" aria-hidden="true"></i>캐시 읽기</dt>
          <dd>${economics.avgCacheReadPerTurn !== null ? formatCompactNumber(economics.avgCacheReadPerTurn) : '—'}</dd>
        </div>
        ${unsplitVal > 0 && html`
          <div>
            <dt><i className="qo-swatch qo-part-unsplit" aria-hidden="true"></i>미분리</dt>
            <dd>${formatCompactNumber(unsplitVal)}</dd>
          </div>
        `}
        <div>
          <dt>출력</dt>
          <dd>${economics.avgOutputPerTurn !== null ? formatCompactNumber(economics.avgOutputPerTurn) : '—'}</dd>
        </div>
        <div>
          <dt>요청/턴</dt>
          <dd>${economics.readingsPerTurn >= 10 ? Math.round(economics.readingsPerTurn) : economics.readingsPerTurn.toFixed(1)}회</dd>
        </div>
      </dl>
      <p className="qo-card-foot mono tnum">
        ${Math.round(economics.windowHours)}h ${economics.turns.toLocaleString('en-US')}턴 (${turnsPerHour >= 10 ? Math.round(turnsPerHour) : turnsPerHour.toFixed(1)}/시)
        ${economics.activeKeepers24h !== null && economics.activeKeepers24h > 0 && economics.turnsPerActiveKeeperDay !== null
          ? ` · 활동 ${economics.activeKeepers24h}기 (기당 ${Math.round(economics.turnsPerActiveKeeperDay)}턴/일)`
          : props.keeperCostsError
            ? ' · 활동 Keeper 조회 실패'
            : economics.activeKeepers24h === 0
              ? ' · 활동 Keeper 0기'
              : ' · 활동 Keeper 미확인'}
      </p>
    </article>
  `
}

// ── 상단 요약 3: 7일 최소 동시 가동 가능 Keeper ──

function KeeperCapacityCard(props: {
  readonly accountsRead: OverviewRead<readonly EnrichedQuotaScope[]>
  readonly metricsRead: OverviewRead<RuntimeMetrics24hSnapshot>
  readonly capacity: SevenDayKeeperCapacity
  readonly keeperCostsError?: string | null
}) {
  const { accountsRead, metricsRead, capacity } = props
  // Single-line admin notice rule: LimitsSection owns the sole admin-only notice.
  if (accountsRead.kind === 'admin_only' || metricsRead.kind === 'admin_only') return null
  if (accountsRead.kind !== 'ready') {
    return html`
      <article className="qo-card" data-testid="qo-keeper-capacity" aria-label="7일 최소 동시 가동 Keeper">
        <div className="qo-card-head">
          <span className="qo-card-kicker">7일 최소 동시 가동 Keeper</span>
        </div>
        ${readNotice(accountsRead)}
      </article>
    `
  }
  if (metricsRead.kind !== 'ready') {
    return html`
      <article className="qo-card" data-testid="qo-keeper-capacity" aria-label="7일 최소 동시 가동 Keeper">
        <div className="qo-card-head">
          <span className="qo-card-kicker">7일 최소 동시 가동 Keeper</span>
        </div>
        ${readNotice(metricsRead)}
      </article>
    `
  }
  if (capacity.kind === 'unavailable') {
    return html`
      <article className="qo-card" data-testid="qo-keeper-capacity" aria-label="7일 최소 동시 가동 Keeper">
        <div className="qo-card-head">
          <span className="qo-card-kicker">7일 최소 동시 가동 Keeper</span>
        </div>
        <p className="qo-note">${capacity.reason}</p>
      </article>
    `
  }
  if (capacity.kind === 'no_turns') {
    return html`
      <article className="qo-card" data-testid="qo-keeper-capacity" aria-label="7일 최소 동시 가동 Keeper">
        <div className="qo-card-head">
          <span className="qo-card-kicker">7일 최소 동시 가동 Keeper</span>
        </div>
        <div className="qo-card-value mono tnum">—</div>
        <p className="qo-card-sub">최근 24시간 턴 기록이 없어 계산할 수 없어요.</p>
      </article>
    `
  }
  if (capacity.kind === 'uncalibrated') {
    return html`
      <article className="qo-card" data-testid="qo-keeper-capacity" aria-label="7일 최소 동시 가동 Keeper">
        <div className="qo-card-head">
          <span className="qo-card-kicker">7일 최소 동시 가동 Keeper</span>
          <span className="qo-pill qo-pill-idle">표본 대기</span>
        </div>
        <div className="qo-card-value mono tnum">미산출</div>
        <p className="qo-card-sub">${capacity.reason}</p>
        <p className="qo-card-foot mono tnum">
          가용 풀 ${capacity.usablePoolCount}개 · 즉시 잔여 7일 창 ${capacity.sevenDayWindowUnits.toFixed(1)}개분
        </p>
      </article>
    `
  }

  const meta = POSTURE_META[capacity.posture]
  const safeTurnsRounded = Math.round(capacity.safeDailyTurns)
  const headline =
    capacity.minConcurrentKeepers !== null
      ? html`최소 <span className="mono tnum">${capacity.minConcurrentKeepers}기</span> 동시`
      : html`약 <span className="mono tnum">${formatCompactNumber(safeTurnsRounded)}턴</span> / 일`

  return html`
    <article className="qo-card" data-testid="qo-keeper-capacity" aria-label="7일 최소 동시 가동 Keeper">
      <div className="qo-card-head">
        <span className="qo-card-kicker">7일 최소 동시 가동 Keeper</span>
        <span className=${`qo-pill ${meta.cls}`}>${meta.label}</span>
      </div>
      <div className="qo-card-value">${headline}</div>
      <p className="qo-card-sub mono tnum">
        일일 안전 예산 ~${safeTurnsRounded.toLocaleString('en-US')}턴/일
        ${capacity.safeDailyTokens !== null ? ` (${formatCompactNumber(capacity.safeDailyTokens)} 토큰)` : ''}
      </p>
      <p className="qo-card-foot">
        ${capacity.activeKeepers24h !== null && capacity.activeKeepers24h > 0
          ? `현재 활동 ${capacity.activeKeepers24h}기 (${Math.round(capacity.currentDailyTurns).toLocaleString('en-US')}턴/일) · `
          : props.keeperCostsError
            ? `활동 Keeper 조회 실패(${props.keeperCostsError})로 턴 예산만 표시 · `
            : capacity.activeKeepers24h === 0
              ? '24시간 활동 Keeper 0기(비-Keeper 호출)로 턴 예산만 표시 · '
              : '활동 Keeper 수 미확인으로 턴 예산만 표시 · '}
        병목: ${capacity.bottleneckSummary}
        ${capacity.uncalibratedUsablePoolCount > 0 ? ` · 미보정 풀 ${capacity.uncalibratedUsablePoolCount}개 제외(하한)` : ''}
      </p>
      ${capacity.pools.length > 0 && html`
        <details className="qo-fold qo-cap-fold" data-testid="qo-capacity-breakdown">
          <summary>산출 근거 (${capacity.pools.length}개 풀)</summary>
          <p className="qo-note qo-cap-formula">
            공식: floor(풀별 7일 무중단 일일 허용 턴 합계 ÷ 활동 Keeper 1기당 일평균 턴)
          </p>
          <ul className="qo-cap-list">
            ${capacity.pools.map((p) => html`
              <li key=${p.poolId}>
                <span className="qo-cap-name">${p.title}</span>
                <span className="qo-cap-src">${CALIBRATION_LABEL[p.calibration]}</span>
                <span className="mono tnum qo-cap-val">
                  ${p.safeDailyTurns !== null ? `~${Math.round(p.safeDailyTurns).toLocaleString('en-US')}턴/일` : '—'}
                </span>
              </li>
            `)}
          </ul>
        </details>
      `}
    </article>
  `
}

// ── 제공사별 가용 상태 및 남은 한도 ──

function resetText(resetsAt: number | null, nowUnix: number): string {
  if (resetsAt === null) return '리셋 시각 없음'
  return formatReleaseSummary(resetsAt, true, nowUnix).countdown
}

function WindowChipView(props: {
  readonly chip: AccountWindowChip
  readonly accountUsable: boolean
  readonly nowUnix: number
}) {
  const { chip, accountUsable, nowUnix } = props
  switch (chip.kind) {
    case 'gating_pct': {
      const pct = Math.round(chip.remainingPct)
      const pctText = formatRemainingPct(chip.remainingPct)
      // When the account is blocked by another spent window (e.g. 7d = 0%),
      // dim non-spent shorter windows (e.g. 5h = 100%) so they never read as runnable.
      const dimmed = !accountUsable && !chip.spent
      const tone = dimmed ? 'qo-meter-idle' : meterToneClass(chip.remainingPct, !chip.spent)
      const resetHint = chip.resetsAt !== null ? ` · ${resetText(chip.resetsAt, nowUnix)}` : ''
      const fullTitle = `${chip.label}: ${pctText} 남음${chip.resetsAt !== null ? ` (${formatLocalReleaseTime(chip.resetsAt, nowUnix) ?? resetText(chip.resetsAt, nowUnix)})` : ''}${dimmed ? ' · 다른 창 소진으로 대기 중' : ''}`
      return html`
        <span className=${`qo-wchip ${dimmed ? 'qo-wchip-dim' : ''} ${chip.spent ? 'qo-wchip-spent' : ''}`} title=${fullTitle}>
          <span className="qo-limit-window" title=${chip.label}>${chip.label}</span>
          <span className="qo-mini-meter" aria-hidden="true">
            <span className=${`qo-meter-fill ${tone}`} style=${{ width: `${pct}%` }}></span>
          </span>
          <span className="mono tnum">${pctText}${resetHint}</span>
        </span>
      `
    }
    case 'reset_elapsed':
      return html`
        <span className="qo-wchip qo-wchip-dim" title=${`${chip.label} · ${chip.text}`}>
          <span className="qo-limit-window" title=${chip.label}>${chip.label}</span>
          <span>${chip.text}</span>
        </span>
      `
    case 'credit_or_note':
      return html`
        <span className=${`qo-wchip ${chip.isCredit ? 'qo-wchip-credit' : 'qo-wchip-dim'}`} title=${`${chip.label} · ${chip.text}`}>
          <span className="qo-limit-window" title=${chip.label}>${chip.label}</span>
          <span className=${chip.isCredit ? 'mono tnum' : ''}>${chip.text}</span>
        </span>
      `
  }
}

function accountCellTooltip(acc: AccountQuotaRow, nowUnix: number): string {
  const parts = [acc.label, acc.statusLabel, acc.summaryText]
  const targetReset = acc.isUsable ? acc.bottleneckResetAt : acc.soonestRecoveryAt
  if (targetReset !== null) {
    parts.push(`${acc.isUsable ? '리셋' : '복구'} ${resetText(targetReset, nowUnix)}`)
  }
  return parts.join(' · ')
}

function SingleAccountPoolRow(props: {
  readonly pool: ProviderPoolRow
  readonly nowUnix: number
  readonly onOpenAccount: (scopeId: string) => void
}) {
  const { pool, nowUnix, onOpenAccount } = props
  const acc = pool.accounts[0]!
  const defaultSingleLabel = `${pool.title} · ${acc.credentialKind}`
  const metaText = acc.label !== defaultSingleLabel && acc.label !== acc.credentialKind ? acc.label : acc.credentialKind
  const extraWindows = acc.effectiveRemainingPct !== null
    ? acc.windows.filter((w) => !(w.kind === 'gating_pct' && w.isBottleneck))
    : acc.status === 'credit' || (!acc.isUsable && acc.windows.some((w) => w.kind === 'credit_or_note' && w.isCredit))
      ? acc.windows.filter((w) => !(w.kind === 'credit_or_note' && w.isCredit))
      : acc.status === 'reset_ready'
        ? (acc.windows.length > 1 ? acc.windows : [])
        : acc.windows.filter((w) => w.kind === 'gating_pct')

  return html`
    <div
      className=${`qo-provider-row ${pool.status === 'exhausted' ? 'qo-provider-exhausted' : ''}`}
      role="listitem"
      data-testid="qo-limit-row"
      data-pool-id=${pool.poolId}
      data-pool-status=${pool.status}
    >
      <div className="qo-provider-main">
        <div className="qo-provider-ident">
          <button
            type="button"
            className="qo-account qo-provider-title"
            data-testid=${`qo-account-${acc.scopeId}`}
            onClick=${() => onOpenAccount(acc.scopeId)}
          >
            ${pool.title}
          </button>
          <span className="qo-provider-meta" title=${metaText}>${metaText}</span>
          ${pool.keeperCount > 0 && html`<span className="qo-meta-chip mono tnum">Keeper ${pool.keeperCount}</span>`}
        </div>

        <span className=${`qo-pill ${pillClassForPool(pool)}`}>${pool.statusLabel}</span>

        <div className="qo-provider-gauge">
          ${acc.effectiveRemainingPct !== null
            ? html`
                ${acc.bottleneckLabel !== null && html`
                  <span className="qo-limit-window" title=${acc.bottleneckLabel}>${acc.bottleneckLabel}</span>
                `}
                <span className="qo-meter" aria-hidden="true">
                  <span
                    className=${`qo-meter-fill ${meterToneClass(acc.effectiveRemainingPct, acc.isUsable)}`}
                    style=${{ width: `${Math.max(0, Math.min(100, acc.effectiveRemainingPct))}%` }}
                  ></span>
                </span>
                <span className="qo-limit-left mono tnum">${formatRemainingPct(acc.effectiveRemainingPct)} 남음</span>
              `
            : html`
                <span className=${`qo-provider-text ${acc.status === 'credit' || acc.windows.some((w) => w.kind === 'credit_or_note' && w.isCredit) ? 'mono tnum' : ''}`}>${pool.primarySummary}</span>
              `}
        </div>

        <span
          className="qo-limit-reset mono tnum"
          title=${formatLocalReleaseTime(pool.timingResetAt, nowUnix) ?? ''}
        >
          ${pool.timingLabel}
        </span>
      </div>

      ${extraWindows.length > 0 && html`
        <div className="qo-window-strip">
          ${extraWindows.map((chip, idx) => html`
            <${WindowChipView}
              key=${`${acc.scopeId}-extra-${idx}`}
              chip=${chip}
              accountUsable=${acc.isUsable}
              nowUnix=${nowUnix}
            />
          `)}
        </div>
      `}
    </div>
  `
}

function MultiAccountPoolRow(props: {
  readonly pool: ProviderPoolRow
  readonly expanded: boolean
  readonly onToggle: () => void
  readonly nowUnix: number
  readonly onOpenAccount: (scopeId: string) => void
}) {
  const { pool, expanded, onToggle, nowUnix, onOpenAccount } = props
  return html`
    <div
      className=${`qo-provider-row ${pool.status === 'exhausted' ? 'qo-provider-exhausted' : ''} ${expanded ? 'qo-provider-open' : ''}`}
      role="listitem"
      data-testid="qo-limit-row"
      data-pool-id=${pool.poolId}
      data-pool-status=${pool.status}
    >
      <div className="qo-provider-main">
        <div className="qo-provider-ident">
          <button
            type="button"
            className="qo-pool-expander"
            data-testid=${`qo-pool-toggle-${pool.poolId}`}
            aria-expanded=${expanded}
            onClick=${onToggle}
          >
            <span className="qo-chevron" aria-hidden="true">${expanded ? '▾' : '▸'}</span>
            <span className="qo-provider-title">${pool.title}</span>
            <span className="qo-meta-chip mono tnum">${pool.totalCount}계정</span>
          </button>
          ${pool.keeperCount > 0 && html`<span className="qo-meta-chip mono tnum">Keeper ${pool.keeperCount}</span>`}
        </div>

        <span className=${`qo-pill ${pillClassForPool(pool)}`}>${pool.statusLabel}</span>

        <div className="qo-provider-gauge qo-provider-gauge-cells">
          <div className="qo-acct-cells" role="group" aria-label=${`${pool.title} 계정별 가용 상태`}>
            ${pool.accounts.map((acc) => {
              const fillPct = !acc.isUsable
                ? 0
                : acc.effectiveRemainingPct !== null
                  ? Math.max(MIN_VISIBLE_CELL_PCT, Math.round(acc.effectiveRemainingPct))
                  : 100
              const cellCls = !acc.isUsable
                ? 'qo-cell-err'
                : acc.effectiveRemainingPct !== null
                  ? meterToneClass(acc.effectiveRemainingPct, true)
                  : 'qo-cell-info'
              const tip = accountCellTooltip(acc, nowUnix)
              return html`
                <button
                  type="button"
                  key=${acc.scopeId}
                  className=${`qo-acct-cell ${!acc.isUsable ? 'qo-acct-cell-empty' : ''}`}
                  data-testid=${expanded ? `qo-cell-${acc.scopeId}` : `qo-account-${acc.scopeId}`}
                  title=${tip}
                  aria-label=${`${tip}, 상세 열기`}
                  onClick=${() => onOpenAccount(acc.scopeId)}
                >
                  ${fillPct > 0 && html`<span className=${`qo-acct-cell-fill ${cellCls}`} style=${{ height: `${fillPct}%` }}></span>`}
                </button>
              `
            })}
          </div>
          <span className="qo-provider-summary mono tnum">${pool.primarySummary}</span>
        </div>

        <div className="qo-provider-right">
          <span
            className="qo-limit-reset mono tnum"
            title=${formatLocalReleaseTime(pool.timingResetAt, nowUnix) ?? ''}
          >
            ${pool.timingLabel}
          </span>
          <button
            type="button"
            className="qo-table-toggle"
            aria-expanded=${expanded}
            onClick=${onToggle}
          >
            ${expanded ? '접기' : '개별 확인'}
          </button>
        </div>
      </div>

      ${expanded && html`
        <div className="qo-acct-list" role="list" data-testid=${`qo-pool-accounts-${pool.poolId}`}>
          ${pool.accounts.map((acc) => {
            const targetReset = acc.isUsable ? acc.bottleneckResetAt : acc.soonestRecoveryAt
            const resetPrefix = acc.isUsable ? '리셋' : '복구'
            return html`
              <div className=${`qo-acct-item ${!acc.isUsable ? 'qo-acct-item-down' : ''}`} role="listitem" key=${acc.scopeId}>
                <div className="qo-acct-ident">
                  <button
                    type="button"
                    className="qo-account"
                    data-testid=${`qo-account-${acc.scopeId}`}
                    onClick=${() => onOpenAccount(acc.scopeId)}
                  >
                    ${acc.label}
                  </button>
                  <span className=${`qo-pill qo-pill-sm ${pillClassForAccount(acc)}`}>${acc.statusLabel}</span>
                </div>
                <div className="qo-acct-windows">
                  ${acc.windows.length > 0
                    ? acc.windows.map((chip, idx) => html`
                        <${WindowChipView}
                          key=${`${acc.scopeId}-w-${idx}`}
                          chip=${chip}
                          accountUsable=${acc.isUsable}
                          nowUnix=${nowUnix}
                        />
                      `)
                    : html`<span className="qo-note">${acc.summaryText}</span>`}
                </div>
                <div className="qo-acct-meta mono tnum">
                  ${acc.keeperCount > 0 && html`<span className="qo-meta-chip">Keeper ${acc.keeperCount}</span>`}
                  ${targetReset !== null && (!acc.isUsable || acc.windows.length === 0) && html`
                    <span className="qo-limit-reset" title=${formatLocalReleaseTime(targetReset, nowUnix) ?? ''}>
                      ${resetPrefix} ${resetText(targetReset, nowUnix)}
                    </span>
                  `}
                  <button type="button" className="qo-table-toggle" onClick=${() => onOpenAccount(acc.scopeId)}>
                    상세
                  </button>
                </div>
              </div>
            `
          })}
        </div>
      `}
    </div>
  `
}

interface FlatAccountTableRow {
  readonly poolTitle: string
  readonly account: AccountQuotaRow
}

function accountTableColumns(nowUnix: number): readonly DataTableColumn<FlatAccountTableRow>[] {
  return [
    { id: 'provider', header: '제공사', accessor: (r) => r.poolTitle, sortable: true },
    { id: 'account', header: '계정', accessor: (r) => r.account.label, sortable: true },
    {
      id: 'status',
      header: '상태',
      accessor: (r) => r.account.statusLabel,
      sortable: true,
      sortValue: (r) => (r.account.isUsable ? 0 : 1),
    },
    {
      id: 'left',
      header: '실효 잔여',
      accessor: (r) =>
        r.account.effectiveRemainingPct !== null
          ? formatRemainingPct(r.account.effectiveRemainingPct)
          : r.account.summaryText,
      numeric: true,
      sortable: true,
      sortValue: (r) => r.account.effectiveRemainingPct ?? (r.account.isUsable ? UNMETERED_TABLE_SORT_SENTINEL : -1),
    },
    {
      id: 'windows',
      header: '창 요약',
      accessor: (r) =>
        r.account.windows
          .map((w) =>
            w.kind === 'gating_pct'
              ? `${w.label} ${Math.round(w.remainingPct)}%`
              : `${w.label} ${w.text}`,
          )
          .join(' · ') || '—',
    },
    {
      id: 'reset',
      header: '리셋 / 복구',
      accessor: (r) => {
        const ts = r.account.isUsable ? r.account.bottleneckResetAt : r.account.soonestRecoveryAt
        return ts === null ? '—' : resetText(ts, nowUnix)
      },
      sortable: true,
      sortValue: (r) =>
        (r.account.isUsable ? r.account.bottleneckResetAt : r.account.soonestRecoveryAt)
        ?? Number.POSITIVE_INFINITY,
    },
    {
      id: 'keepers',
      header: 'Keeper',
      accessor: (r) => (r.account.keeperCount > 0 ? String(r.account.keeperCount) : '—'),
      numeric: true,
      sortable: true,
      sortValue: (r) => r.account.keeperCount,
    },
  ]
}

function LimitsSection(props: {
  readonly accountsRead: OverviewRead<readonly EnrichedQuotaScope[]>
  readonly view: ProviderPoolQuotaView | null
  readonly nowUnix: number
  readonly onOpenAccount: (scopeId: string) => void
}) {
  const [table, setTable] = useState(false)
  const [expandedPools, setExpandedPools] = useState<ReadonlySet<string>>(() => new Set())
  const { accountsRead: read, view } = props

  const togglePool = (poolId: string) => {
    setExpandedPools((prev) => {
      const next = new Set(prev)
      if (next.has(poolId)) next.delete(poolId)
      else next.add(poolId)
      return next
    })
  }

  if (read.kind !== 'ready' || view === null) {
    return html`<${Section} title="제공사별 가용 상태 및 한도" testId="qo-limits">${read.kind !== 'ready' ? readNotice(read) : null}<//>`
  }

  const flatRows: FlatAccountTableRow[] = view.pools.flatMap((pool) =>
    pool.accounts.map((account) => ({ poolTitle: pool.title, account })),
  )
  const usablePools = view.pools.filter((p) => p.status !== 'exhausted')
  const exhaustedPools = view.pools.filter((p) => p.status === 'exhausted')

  const renderPool = (pool: ProviderPoolRow) =>
    pool.totalCount === 1
      ? html`<${SingleAccountPoolRow} key=${pool.poolId} pool=${pool} nowUnix=${props.nowUnix} onOpenAccount=${props.onOpenAccount} />`
      : html`
          <${MultiAccountPoolRow}
            key=${pool.poolId}
            pool=${pool}
            expanded=${expandedPools.has(pool.poolId)}
            onToggle=${() => togglePool(pool.poolId)}
            nowUnix=${props.nowUnix}
            onOpenAccount=${props.onOpenAccount}
          />
        `

  return html`
    <${Section}
      title="제공사별 가용 상태 및 한도"
      testId="qo-limits"
      aside=${view.pools.length > 0 && html`
        <span className="qo-totals mono tnum">가용 ${view.usablePoolCount} / ${view.totalPoolCount} 풀</span>
        <${TableToggle} open=${table} onToggle=${() => setTable(!table)} testId="qo-limits-table-toggle" />
      `}
    >
      ${view.pools.length === 0 && view.silent.length === 0
        && html`<p className="qo-note">사용량을 보고하는 계정이 없어요.</p>`}

      ${usablePools.length > 0 && html`
        <div className="qo-pool-group">
          ${exhaustedPools.length > 0 && html`<div className="qo-group-label">지금 작업 가능 (${usablePools.length})</div>`}
          <div className="qo-provider-list" role="list">
            ${usablePools.map(renderPool)}
          </div>
        </div>
      `}

      ${exhaustedPools.length > 0 && html`
        <div className="qo-pool-group">
          ${usablePools.length > 0 && html`<div className="qo-group-label qo-group-label-down">소진 · 차단됨 (${exhaustedPools.length})</div>`}
          <div className="qo-provider-list" role="list">
            ${exhaustedPools.map(renderPool)}
          </div>
        </div>
      `}

      ${table && flatRows.length > 0 && html`
        <${DataTable}
          caption="계정별 남은 한도"
          data=${flatRows}
          getRowId=${(row: FlatAccountTableRow) => row.account.scopeId}
          columns=${accountTableColumns(props.nowUnix)}
          initialSort=${{ id: 'status' }}
        />
      `}

      ${view.silent.length > 0 && html`
        <details className="qo-fold" data-testid="qo-limits-silent">
          <summary>한도를 알려 주지 않은 계정 ${view.silent.length}개</summary>
          <ul className="qo-silent-list">
            ${view.silent.map((entry) => html`
              <li key=${entry.scopeId}>
                <button
                  type="button"
                  className="qo-account"
                  data-testid=${`qo-account-${entry.scopeId}`}
                  onClick=${() => props.onOpenAccount(entry.scopeId)}
                >
                  ${entry.label}
                </button>
              </li>
            `)}
          </ul>
        </details>
      `}
    <//>
  `
}

// ── 지금 도는 요청 ──

function PoolRowView(props: {
  readonly row: PoolRow
  readonly formatRuntimeName: (runtimeId: string) => string
}) {
  const { row, formatRuntimeName } = props
  const rawNames = row.runtimeIds.join(' · ')
  const displayNames = row.runtimeIds.map(formatRuntimeName).join(' · ')
  // The border says what the pool is doing; only a running pool moves. The
  // counts say the same in words, so the motion is decoration.
  const state = poolState(row)
  return html`
    <div className="qo-pool" role="listitem" data-state=${state} data-testid=${`qo-pool-${row.pool}`}>
      <span className="qo-pool-name mono" title=${displayNames !== rawNames ? `${displayNames} (${rawNames})` : rawNames}>
        ${state === 'running' && html`<span className="qo-live-dot" aria-hidden="true"></span>`}${displayNames}
      </span>
      ${row.kind === 'read'
        ? html`
            <span className="qo-meter" aria-hidden="true">
              <span className="qo-meter-fill" style=${{ width: `${row.max > 0 ? Math.min(100, (row.active / row.max) * 100) : 0}%` }}></span>
            </span>
            <span className="mono tnum">
              ${row.active} / ${row.max} · <span className=${row.queue > 0 ? 'qo-pool-queue' : undefined}>대기 ${row.queue}</span>
            </span>
          `
        : html`<span className="qo-note">읽지 못함</span><span></span>`}
    </div>
  `
}

/** Pools running or queueing a request show at once; pools with nothing to
 *  do fold behind one line, so the few that work are not lost among them. */
function PoolsSection(props: {
  readonly resolved: OverviewRead<RuntimeResolvedPayload>
  readonly formatRuntimeName: (runtimeId: string) => string
}) {
  const [idleOpen, setIdleOpen] = useState(false)
  const read = props.resolved
  if (read.kind !== 'ready') {
    return html`<${Section} title="지금 도는 요청" testId="qo-pools">${readNotice(read)}<//>`
  }
  const pools = read.data.provider_admission_pools
  if (pools === undefined) {
    return html`<${Section} title="지금 도는 요청" testId="qo-pools"><p className="qo-note">이 서버는 슬롯 풀을 보내지 않아요.</p><//>`
  }
  const view = poolView(pools)
  return html`
    <${Section} title="지금 도는 요청" testId="qo-pools"
      aside=${view.rows.length > 0 && html`
        <span className="qo-totals mono tnum">${view.active} / ${view.max} · 대기 ${view.queue}${view.unread > 0 ? ` · 읽지 못한 풀 ${view.unread}` : ''}</span>
      `}>
      ${view.rows.length === 0
        ? html`<p className="qo-note">동시 요청 수를 정한 런타임이 없어요.</p>`
        : html`
            ${view.busy.length === 0 && html`<p className="qo-note">도는 요청도 기다리는 요청도 없어요.</p>`}
            ${(view.busy.length > 0 || idleOpen) && html`
              <div className="qo-pool-grid" role="list">
                ${view.busy.map((row) => html`<${PoolRowView} key=${row.pool} row=${row} formatRuntimeName=${props.formatRuntimeName} />`)}
                ${idleOpen && view.idle.map((row) => html`<${PoolRowView} key=${row.pool} row=${row} formatRuntimeName=${props.formatRuntimeName} />`)}
              </div>
            `}
            ${view.idle.length > 0 && html`
              <button type="button" className="qo-table-toggle" aria-expanded=${idleOpen} data-testid="qo-pools-idle"
                onClick=${() => setIdleOpen(!idleOpen)}>${idleOpen ? '접기' : `쉬는 풀 ${view.idle.length}개`}</button>
            `}
          `}
    <//>
  `
}

/** The provider pools the accounts read describes, or null until it is read. */
function usePoolView(props: QuotasOverviewProps): ProviderPoolQuotaView | null {
  const emails = props.accountEmails ?? EMPTY_EMAILS
  return useMemo(
    () => (props.accounts.kind === 'ready' ? buildProviderPoolView(props.accounts.data, emails, props.nowUnix) : null),
    [props.accounts, emails, props.nowUnix],
  )
}

/** A runtime id in the words the pools use for its provider. */
function useRuntimeNames(
  props: QuotasOverviewProps,
  poolViewData: ProviderPoolQuotaView | null,
): (runtimeId: string) => string {
  const providerTitleById = poolViewData?.providerTitleById ?? EMPTY_TITLES
  const runtimeProviderTitleById = poolViewData?.runtimeProviderTitleById ?? EMPTY_TITLES
  const runtimeById = useMemo(
    () =>
      props.resolved.kind === 'ready'
        ? new Map(props.resolved.data.runtimes.map((rt) => [rt.id, rt]))
        : new Map<string, RuntimeResolution>(),
    [props.resolved],
  )
  return useMemo(
    () => (runtimeId: string) =>
      humanRuntimeLabel(runtimeId, runtimeById, providerTitleById, runtimeProviderTitleById),
    [runtimeById, providerTitleById, runtimeProviderTitleById],
  )
}

/** The now tab: whether Keepers can work, and the requests running now. */
export function QuotasNowOverview(props: QuotasOverviewProps) {
  const [standingsTableOpen, setStandingsTableOpen] = useState(false)
  const readiness = useMemo(
    () => (props.resolved.kind === 'ready' ? computeFleetReadiness(props.resolved.data, props.nowUnix) : null),
    [props.resolved, props.nowUnix],
  )
  const poolViewData = usePoolView(props)
  const formatRuntimeName = useRuntimeNames(props, poolViewData)

  return html`
    <div className="qo" data-testid="quotas-overview">
      <div className="qo-section qo-summary-wrap">
        <div className="qo-summary-grid qo-summary-grid-1">
          <${ReadinessCard}
            overviewProps=${props}
            readiness=${readiness}
            poolViewData=${poolViewData}
            tableOpen=${standingsTableOpen}
            onToggleTable=${() => setStandingsTableOpen(!standingsTableOpen)}
          />
        </div>
        ${standingsTableOpen && props.resolved.kind === 'ready' && readiness !== null && html`
          <${DataTable}
            caption="런타임 상태"
            data=${props.resolved.data.runtimes}
            getRowId=${(rt: RuntimeResolution) => rt.id}
            columns=${standingColumns(readiness.keeperIds, props.nowUnix)}
            initialSort=${{ id: 'standing' }}
          />
        `}
      </div>

      <${PoolsSection}
        resolved=${props.resolved}
        formatRuntimeName=${formatRuntimeName}
      />
    </div>
  `
}

/** The limits tab: what each provider and account has left. */
export function QuotasLimitsOverview(props: QuotasOverviewProps & {
  readonly onOpenAccount: (scopeId: string) => void
}) {
  const poolViewData = usePoolView(props)
  return html`
    <div className="qo" data-testid="quotas-overview">
      <${LimitsSection}
        accountsRead=${props.accounts}
        view=${poolViewData}
        nowUnix=${props.nowUnix}
        onOpenAccount=${props.onOpenAccount}
      />
    </div>
  `
}

/** The usage tab: tokens per turn, the capacity estimate and tokens by runtime. */
export function QuotasUsageOverview(props: QuotasOverviewProps) {
  const poolViewData = usePoolView(props)
  const formatRuntimeName = useRuntimeNames(props, poolViewData)

  const readyMetrics =
    props.metrics.kind === 'ready' && props.metrics.data.state === 'ready'
      ? props.metrics.data
      : null

  const economics = useMemo(
    () => computeTurnEconomics(props.metrics.kind === 'ready' ? props.metrics.data : null, props.keeperCosts ?? null),
    [props.metrics, props.keeperCosts],
  )

  const capacity = useMemo(
    () =>
      computeSevenDayCapacity({
        pools: poolViewData?.pools ?? [],
        silentScopes: poolViewData?.silentScopes ?? [],
        metrics: readyMetrics,
        history: props.history ?? null,
        economics,
        nowUnix: props.nowUnix,
      }),
    [poolViewData, readyMetrics, props.history, economics, props.nowUnix],
  )

  // Only an Admin has this tab (quotas-tab.ts), so both cards always draw.
  return html`
    <div className="qo" data-testid="quotas-overview">
      <div className="qo-section qo-summary-wrap">
        <div className="qo-summary-grid qo-summary-grid-2">
          <${TurnEconomicsCard}
            metricsRead=${props.metrics}
            economics=${economics}
            keeperCostsError=${props.keeperCostsError}
          />
          <${KeeperCapacityCard}
            accountsRead=${props.accounts}
            metricsRead=${props.metrics}
            capacity=${capacity}
            keeperCostsError=${props.keeperCostsError}
          />
        </div>
      </div>

      <${TokensSection}
        metrics=${props.metrics}
        formatRuntimeName=${formatRuntimeName}
      />
    </div>
  `
}
