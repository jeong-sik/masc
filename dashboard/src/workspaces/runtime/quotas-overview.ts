/**
 * The parts of Quotas's three tabs (RFC
 * quotas-says-who-works-what-is-usable-and-when-limits-free, D1):
 * - QuotasNowOverview (지금): the turns running now (quotas-now-running.ts),
 *   the Exact lane runs open now (quotas-now-lane-runs.ts), the Keeper and
 *   Exact lane lines and the accounts by the server's standing
 *   (quotas-now-accounts.ts).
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
import type { Observed } from '../../core'
import { DataTable, type DataTableColumn } from '../../components/primitives/data-table'
import type { WorkspaceInspectPayload } from '../types'
import { formatLocalReleaseTime, formatReleaseSummary } from './quota-rest-groups'
import { formatObservedClock, formatObservedInstant } from './quotas-freshness'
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
  formatRemainingPct,
  humanRuntimeLabel,
  type AccountQuotaRow,
  type AccountWindowChip,
  isMeteredChip,
  type ProviderPoolQuotaView,
  type ProviderPoolRow,
  type RowObservation,
} from './quotas-overview-model'
import { NowAccountStandings, NowLaneLines, type NowStandingsProps } from './quotas-now-accounts'
import { NowRunningTurns } from './quotas-now-running'
import type { RunningTurnsRead } from './use-running-turns'
import { NowLaneRuns } from './quotas-now-lane-runs'
import {
  OpencodeGoGatewaySpend,
  poolReportsOpencodeGoUsage,
  type GatewaySpendRead,
} from './quotas-gateway-spend'
import type { LaneRunsResponse } from '../../api/dashboard-exact-lane-runs'
import { readNotice, Section, TableToggle, type OverviewRead } from './quotas-overview-parts'
import { TokensSection } from './quotas-tokens'
import {
  formatCompactNumber,
  type KeeperCostsPayload,
  type ProviderUsageHistoryResponse,
  type RuntimeResolution,
  type RuntimeResolvedPayload,
  type SetupAccountEmail,
} from './types'
import './quotas-overview.css'

export interface QuotasOverviewProps {
  readonly resolved: OverviewRead<RuntimeResolvedPayload>
  readonly accounts: OverviewRead<readonly EnrichedQuotaScope[]>
  readonly accountEmails?: ReadonlyMap<string, SetupAccountEmail>
  readonly history?: ProviderUsageHistoryResponse | null
  readonly metrics: OverviewRead<RuntimeMetrics24hSnapshot>
  readonly keeperCosts?: KeeperCostsPayload | null
  readonly keeperCostsError?: string | null
  /** What the OpenCode Go gateway said each Keeper's requests spent; drawn
   *  under the pools when one of them reports the OpenCode Go usage window. */
  readonly gatewaySpend?: GatewaySpendRead
  readonly nowUnix: number
  readonly onInspect: (payload: WorkspaceInspectPayload) => void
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
        <p className="qo-card-sub">최근 24시간 실행된 턴이 없습니다.</p>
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
        <p className="qo-card-sub">최근 24시간 턴 기록이 없어 계산할 수 없습니다.</p>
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

/** 「관측 오늘 10:50」, or 「마지막 관측 …」 for a value the screen no longer
 *  shows because its reset passed; how long ago goes in the title (D11). */
function observationText(observed: RowObservation, nowUnix: number): { readonly text: string; readonly title: string } {
  const prefix = observed.lastBeforeReset ? '마지막 ' : ''
  return {
    text: `${prefix}${formatObservedClock(observed.at, nowUnix)}`,
    title: `${prefix}${formatObservedInstant(observed.at, nowUnix)}`,
  }
}

/** 「· 관측 오늘 10:50」 after a window's value. One line, so the clock never
 *  breaks from its label; put a space before it so a narrow chip breaks
 *  there. */
function ObservedTag(props: { readonly observed: RowObservation; readonly nowUnix: number }) {
  const { text, title } = observationText(props.observed, props.nowUnix)
  return html`<span style=${{ whiteSpace: 'nowrap' }} title=${title}>${`· ${text}`}</span>`
}

const RAW_WINDOW_LABELS: Readonly<Record<string, string>> = {
  seven_day_overage_included: '7일 추가 한도',
  five_hour_overage_included: '5시간 추가 한도',
  monthly: '월간',
  weekly: '주간',
  daily: '일간',
  'free model requests, daily': '무료 모델 일간 요청',
  '1 x unit 5': '단위 한도 (1×5)',
}

function humanWindowDisplayLabel(rawLabel: string): string {
  const direct = RAW_WINDOW_LABELS[rawLabel]
  if (direct !== undefined) return direct
  const parenIdx = rawLabel.indexOf(' (')
  if (parenIdx > 0 && rawLabel.endsWith(')')) {
    const mapped = RAW_WINDOW_LABELS[rawLabel.slice(0, parenIdx)]
    if (mapped !== undefined) return `${mapped}${rawLabel.slice(parenIdx)}`
  }
  return rawLabel
}

const PLAN_PROVIDER_PREFIXES: Readonly<Record<string, string>> = {
  claude_max: 'max',
  claude_team: 'team',
  claude_pro: 'pro',
  claude_enterprise: 'enterprise',
  chatgpt_plus: 'plus',
  chatgpt_pro: 'pro',
  chatgpt_team: 'team',
}

function normalizePlanPart(part: string): string {
  const direct = PLAN_PROVIDER_PREFIXES[part]
  if (direct !== undefined) return direct
  const hashIdx = part.indexOf(' #')
  if (hashIdx > 0) {
    const mapped = PLAN_PROVIDER_PREFIXES[part.slice(0, hashIdx)]
    if (mapped !== undefined) return `${mapped}${part.slice(hashIdx)}`
  }
  return part
}

function splitAccountDisplayLabel(rawLabel: string): {
  readonly primary: string
  readonly planSuffix: string | null
} {
  const sep = rawLabel.indexOf(' · ')
  if (sep <= 0) return { primary: rawLabel, planSuffix: null }
  const primary = rawLabel.slice(0, sep)
  const suffix = rawLabel.slice(sep + 3)
  const parts = suffix.split(' · ')
  if (primary.includes('@') || parts.some((part) => part in PLAN_PROVIDER_PREFIXES)) {
    return { primary, planSuffix: parts.map(normalizePlanPart).join(' · ') }
  }
  return { primary: rawLabel, planSuffix: null }
}

function rowCurrentObservation(
  summaryObserved: RowObservation | null,
  chips: readonly AccountWindowChip[],
): RowObservation | null {
  if (summaryObserved !== null) return summaryObserved
  const currentChips = chips.filter((chip) => chip.kind !== 'reset_elapsed')
  if (currentChips.length === 0) return null
  return {
    at: Math.min(...currentChips.map((chip) => chip.observedAt)),
    lastBeforeReset: false,
  }
}

function windowAllowance(chip: Extract<AccountWindowChip, { kind: 'gating_pct' }>): string {
  const remaining = formatRemainingPct(chip.remainingPct)
  return chip.blockedByGroup ? `${remaining} (그룹 대기)` : remaining
}

function WindowChipView(props: {
  readonly chip: AccountWindowChip
  readonly accountUsable: boolean
  readonly nowUnix: number
  readonly rowObservedClock?: string | null
}) {
  const { chip, accountUsable, nowUnix } = props
  const displayLabel = humanWindowDisplayLabel(chip.label)
  const titleLabel = displayLabel !== chip.label ? `${displayLabel} (${chip.label})` : chip.label
  const obs: RowObservation = { at: chip.observedAt, lastBeforeReset: chip.kind === 'reset_elapsed' }
  const obsText = observationText(obs, nowUnix)
  const showInlineObserved = obs.lastBeforeReset || props.rowObservedClock == null || obsText.text !== props.rowObservedClock
  switch (chip.kind) {
    case 'gating_pct': {
      const pctText = windowAllowance(chip)
      const dimmed = chip.blockedByGroup || (!accountUsable && !chip.spent)
      const tone = dimmed ? 'qo-meter-idle' : meterToneClass(chip.remainingPct, !chip.spent)
      const resetHint = chip.resetsAt !== null ? ` · ${resetText(chip.resetsAt, nowUnix)}` : ''
      const reason = chip.blockedByGroup
        ? ' · 같은 모델 그룹의 다른 한도 소진'
        : dimmed ? ' · 계정 대기 중' : ''
      const fullTitle = `${titleLabel} ${formatRemainingPct(chip.remainingPct)} 남음${chip.resetsAt !== null ? ` (${formatLocalReleaseTime(chip.resetsAt, nowUnix) ?? resetText(chip.resetsAt, nowUnix)})` : ''}${reason} · ${obsText.title}`
      return html`
        <span className=${`qo-wchip ${dimmed ? 'qo-wchip-dim' : ''} ${chip.spent ? 'qo-wchip-spent' : ''}`} title=${fullTitle}>
          <span className="qo-limit-window" title=${chip.label}>${displayLabel}</span>
          <span className="qo-mini-meter" aria-hidden="true">
            <span className=${`qo-meter-fill ${tone}`} style=${{ width: `${chip.remainingPct}%` }}></span>
          </span>
          <span className="mono tnum"><span style=${{ whiteSpace: 'nowrap' }}>${pctText}${resetHint}</span>${showInlineObserved && html`${' '}<${ObservedTag} observed=${obs} nowUnix=${nowUnix} />`}</span>
        </span>
      `
    }
    case 'reset_elapsed':
      return html`
        <span className="qo-wchip qo-wchip-dim" title=${`${titleLabel} · ${chip.text} · ${obsText.title}`}>
          <span className="qo-limit-window" title=${chip.label}>${displayLabel}</span>
          <span className="qo-wsep" aria-hidden="true">·</span>
          <span>${chip.text}${' '}<${ObservedTag} observed=${obs} nowUnix=${nowUnix} /></span>
        </span>
      `
    case 'credit_or_note': {
      const meter = chip.meter
      const resetHint = meter && meter.resetsAt !== null ? ` · ${resetText(meter.resetsAt, nowUnix)}` : ''
      const spent = meter !== undefined && meter.remainingPct <= 0
      // Room a held-back account cannot use now is grey, as on a gating meter.
      const waiting = meter !== undefined && !accountUsable && !spent
      const look = chip.isCredit
        ? 'qo-wchip-credit'
        : meter === undefined || waiting ? 'qo-wchip-dim' : spent ? 'qo-wchip-spent' : ''
      const reason = waiting ? ' · 계정 대기 중' : ''
      return html`
        <span className=${`qo-wchip ${look}`} title=${`${titleLabel} · ${chip.text}${reason} · ${obsText.title}`}>
          <span className="qo-limit-window" title=${chip.label}>${displayLabel}</span>
          ${meter
            ? html`
                <span className="qo-mini-meter" aria-hidden="true">
                  <span className=${`qo-meter-fill ${waiting ? 'qo-meter-idle' : meterToneClass(meter.remainingPct, !spent)}`} style=${{ width: `${meter.remainingPct}%` }}></span>
                </span>
              `
            : html`<span className="qo-wsep" aria-hidden="true">·</span>`}
          <span className=${chip.isCredit || meter ? 'mono tnum' : ''}>${chip.text}${resetHint}${showInlineObserved && html`${' '}<${ObservedTag} observed=${obs} nowUnix=${nowUnix} />`}</span>
        </span>
      `
    }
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
        : acc.windows.filter((w) => w.kind === 'gating_pct' || isMeteredChip(w))
  const rowObs = rowCurrentObservation(acc.summaryObserved, extraWindows)
  const rowObsText = rowObs !== null ? observationText(rowObs, nowUnix) : null
  const rowObservedClock = rowObs !== null && !rowObs.lastBeforeReset && rowObsText !== null ? rowObsText.text : null
  const hasInlineNoteSummary = acc.windows.some(
    (w) => !isMeteredChip(w) && (w.kind === 'credit_or_note' || w.kind === 'reset_elapsed'),
  )
  const replaceNoteOnlyFallback =
    acc.status === 'note_only' && acc.effectiveRemainingPct === null && !hasInlineNoteSummary
  const meteredExtraCount = replaceNoteOnlyFallback ? extraWindows.filter(isMeteredChip).length : 0
  const textSummary = replaceNoteOnlyFallback
    ? meteredExtraCount > 0
      ? `차단 여부 미확인 · ${meteredExtraCount}개 창`
      : '한도 수치 미보고'
    : pool.primarySummary
  const isCreditText = !replaceNoteOnlyFallback && (acc.status === 'credit' || acc.windows.some((w) => w.kind === 'credit_or_note' && w.isCredit))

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
                  <span className="qo-limit-window" title=${acc.bottleneckLabel}>${humanWindowDisplayLabel(acc.bottleneckLabel)}</span>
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
                <span className=${`qo-provider-text ${replaceNoteOnlyFallback ? 'qo-provider-text-muted' : ''} ${isCreditText ? 'mono tnum' : ''}`}>${textSummary}</span>
              `}
        </div>

        <span
          className="qo-limit-reset mono tnum"
          title=${formatLocalReleaseTime(pool.timingResetAt, nowUnix) ?? ''}
        >
          ${pool.timingLabel}
          ${rowObsText !== null && html`
            <span style=${{ display: 'block' }} title=${rowObsText.title}>
              ${rowObsText.text}
            </span>
          `}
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
              rowObservedClock=${rowObservedClock}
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
              // A fresh usage report can reach the view before the server
              // updates standing. Only positive balances need a visible minimum.
              const empty = !acc.isUsable || acc.effectiveRemainingPct === 0
              const fillPct = empty
                ? 0
                : acc.effectiveRemainingPct !== null
                  ? Math.max(MIN_VISIBLE_CELL_PCT, acc.effectiveRemainingPct)
                  : 100
              const cellCls = acc.effectiveRemainingPct !== null
                ? meterToneClass(acc.effectiveRemainingPct, acc.isUsable)
                : 'qo-cell-info'
              const tip = accountCellTooltip(acc, nowUnix)
              return html`
                <button
                  type="button"
                  key=${acc.scopeId}
                  className=${`qo-acct-cell ${empty ? 'qo-acct-cell-empty' : ''}`}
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
            const { primary, planSuffix } = splitAccountDisplayLabel(acc.label)
            const acctObs = rowCurrentObservation(null, acc.windows)
            const acctObsText = acctObs !== null ? observationText(acctObs, nowUnix) : null
            const rowObservedClock = acctObsText?.text ?? null
            return html`
              <div className=${`qo-acct-item ${!acc.isUsable ? 'qo-acct-item-down' : ''}`} role="listitem" key=${acc.scopeId}>
                <div className="qo-acct-ident">
                  <button
                    type="button"
                    className="qo-account"
                    data-testid=${`qo-account-${acc.scopeId}`}
                    title=${acc.label}
                    onClick=${() => onOpenAccount(acc.scopeId)}
                  >
                    <span className="qo-acct-primary">${primary}</span>
                    ${planSuffix !== null && html`<span className="sr-only">${' · '}</span><span className="qo-acct-plan">${planSuffix}</span>`}
                  </button>
                </div>
                <span className=${`qo-pill qo-pill-sm ${pillClassForAccount(acc)}`}>${acc.statusLabel}</span>
                <div className="qo-acct-windows">
                  ${acc.windows.length > 0
                    ? acc.windows.map((chip, idx) => html`
                        <${WindowChipView}
                          key=${`${acc.scopeId}-w-${idx}`}
                          chip=${chip}
                          accountUsable=${acc.isUsable}
                          nowUnix=${nowUnix}
                          rowObservedClock=${rowObservedClock}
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
                  ${acctObsText !== null && html`
                    <span className="qo-obs-clock" title=${acctObsText.title}>${acctObsText.text}</span>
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
          .map((w) => {
            const displayLabel = humanWindowDisplayLabel(w.label)
            const label = displayLabel !== w.label ? `${displayLabel} (${w.label})` : w.label
            return w.kind === 'gating_pct'
              ? `${label} ${windowAllowance(w)}`
              : `${label} ${w.text}`
          })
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
        && html`<p className="qo-note">사용량을 보고하는 계정이 없습니다.</p>`}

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

/** The now tab: the turns running now, the Exact lane runs open now, the
 *  Keeper and Exact lane lines, and the accounts by the server's standing. */
export interface QuotasNowOverviewProps extends QuotasOverviewProps {
  /** The turns read and the previews the stream brought since (D2). */
  readonly running: RunningTurnsRead
  /** The Exact lane runs open now; absent for a session that is not Admin
   *  (D13). */
  readonly laneRuns: Observed<LaneRunsResponse>
  /** This session edits the host's provider config: a block on a missing or
   *  refused key links to that account's key (D1). */
  readonly canManageHost: boolean
  readonly onNavigate: (path: string) => void
}

export function QuotasNowOverview(props: QuotasNowOverviewProps) {
  const standings: NowStandingsProps = { ...props, accountEmails: props.accountEmails ?? EMPTY_EMAILS }

  return html`
    <div className="qo" data-testid="quotas-overview">
      <${NowRunningTurns}
        turns=${props.running.turns}
        previews=${props.running.previews}
        resolved=${props.resolved}
        accounts=${props.accounts}
        accountEmails=${standings.accountEmails}
        onNavigate=${props.onNavigate}
      />
      <${NowLaneRuns} runs=${props.laneRuns} />
      <${NowLaneLines} ...${standings} />
      <${NowAccountStandings} ...${standings} />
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
      ${props.gatewaySpend !== undefined && poolViewData?.pools.some(poolReportsOpencodeGoUsage) && html`
        <${OpencodeGoGatewaySpend} read=${props.gatewaySpend} />
      `}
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
