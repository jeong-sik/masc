import { isUtilizationSpent, isWindowCurrentlySpent } from '../../lib/quota-window'
import { isJsonRecord } from '../../lib/wire-decode'
import { formatAccountEmailEntry } from './quota-rest-groups'
import { runtimeLivenessBlock } from './runtime-liveness'
import {
  canonicalizeCurrency,
  classifyQuotaScope,
  formatCreditAmount,
  formatCreditBalance,
  maxUtilizationPct,
  windowKindLabel,
  type ProviderUsageHistoryPoint,
  type ProviderUsageHistoryResponse,
  type ProviderUsageScope,
  type ProviderUsageWindow,
  type ProviderUsageWindowKind,
  type RuntimeAssignment,
  type RuntimeCredentialState,
  type RuntimeLaneSnapshot,
  type RuntimeResolution,
  type SetupAccountEmail,
} from './types'

export type QuotaScopeFilter = 'usable' | 'credits' | 'healthy_sub' | 'api_ready' | 'unusable' | 'all'
export type QuotaScopeSort = 'default' | 'util_desc' | 'util_asc' | 'reset_soon' | 'calls_desc' | 'name'
export type QuotaGroupKey = 'credits' | 'healthy_sub' | 'api_ready' | 'unusable'

export type UnusableReason =
  | 'missing_credential'
  | 'unconfigured'
  | 'credential_refused'
  | 'payment_refused'
  | 'exhausted_resting'

export type ApiUnreportedKind =
  | 'local_runtime'
  | 'no_balance_api'
  | 'client_managed'
  | 'person_scoped'
  | 'spend_only'

export type ScopeUsability =
  | { readonly kind: 'usable_credit' }
  | { readonly kind: 'usable_overage'; readonly inUse: boolean }
  | { readonly kind: 'usable_subscription' }
  | { readonly kind: 'usable_api_unreported' }
  | { readonly kind: 'unusable'; readonly reason: UnusableReason }

export interface ScopeCreditBalance {
  readonly remaining: number
  readonly total: number | null
  readonly currency: string
  readonly label: string
}

export interface CurrencyBalanceTotal {
  readonly currency: string
  readonly formatted: string
}

export function isScopeUsable(usability: ScopeUsability): boolean {
  return usability.kind !== 'unusable'
}

export function apiUnreportedBadgeLabel(kind: ApiUnreportedKind): string {
  switch (kind) {
    case 'local_runtime':
      return '로컬 실행'
    case 'no_balance_api':
      return '잔액 API 미제공'
    case 'client_managed':
      return '클라이언트 로그인 · 미보고'
    case 'person_scoped':
      return '개인 계정별 자격 증명'
    case 'spend_only':
      return '누적 사용량만 보고'
  }
}

export function apiUnreportedDescription(kind: ApiUnreportedKind): string {
  switch (kind) {
    case 'local_runtime':
      return '로컬 서버에서 직접 실행되는 런타임입니다 (원격 크레딧·할당량 없음).'
    case 'no_balance_api':
      return 'API 키가 설정되어 호출 가능하지만, 이 제공자는 남은 크레딧 잔액 API를 제공하지 않습니다.'
    case 'client_managed':
      return '클라이언트 OAuth/CLI 로그인을 사용합니다. 첫 호출 또는 폴링 이후 사용량 창이 표시됩니다.'
    case 'person_scoped':
      return '다중 계정 모드에서는 로그인한 사용자별 자격 증명을 사용합니다.'
    case 'spend_only':
      return '남은 잔액 한도 없이 누적 사용 금액만 보고되는 API 키입니다.'
  }
}

export function unusableReasonLabel(reason: UnusableReason): string {
  switch (reason) {
    case 'missing_credential':
      return '자격 증명 미설정'
    case 'unconfigured':
      return '미구성'
    case 'credential_refused':
      return '인증 거부'
    case 'payment_refused':
      return '결제 거절'
    case 'exhausted_resting':
      return '한도 소진 · 휴식 중'
  }
}

export interface RuntimeCallMetricRow {
  readonly runtime_id: string
  readonly entry_count: number
  readonly success_count: number
  readonly error_count: number
  readonly total_tool_calls: number
  readonly total_input_tokens: number | null
  readonly total_output_tokens: number | null
  readonly total_cache_read_tokens: number | null
  readonly total_cost_usd: number | null
  readonly p50_latency_ms: number | null
  readonly p95_latency_ms: number | null
}

export type RuntimeMetrics24hSnapshot =
  | {
      readonly state: 'ready'
      readonly windowMinutes: number
      readonly observedAt: number
      readonly attributedEntries: number
      readonly unattributedEntries: number
      readonly runtimes: readonly RuntimeCallMetricRow[]
    }
  | {
      readonly state: 'unavailable'
      readonly reason: string
    }

export interface ScopeCallSummary {
  readonly calls: number
  readonly success: number
  readonly errors: number
  readonly toolCalls: number
  readonly inputTokens: number | null
  readonly outputTokens: number | null
  readonly cacheReadTokens: number | null
  readonly costUsd: number | null
  readonly runtimes: readonly RuntimeCallMetricRow[]
}

export interface WindowBurnAnalysis {
  readonly label: string
  readonly limitId: string | null
  readonly durationSec: number | null
  readonly windowStartSec: number | null
  readonly observedAtSec: number
  readonly resetsAtSec: number | null
  readonly spent: boolean
  readonly utilizationPct: number | null
  /** Elapsed time from estimated window start (resets_at - duration) to observed_at. */
  readonly elapsedSinceStartSec: number | null
  /** Remaining time from nowUnix until resets_at. */
  readonly remainingToResetSec: number | null
  /** Projected total duration at current observed burn pace (only when active, pct >= 5, elapsed >= 60s). */
  readonly projectedTotalSec: number | null
  readonly source: string
  readonly role: ProviderUsageWindow['role']
}

export interface ScopeHistorySummary {
  readonly days: number
  readonly observedDays: number
  readonly exhaustedDays: number
  readonly peakPct: number | null
  readonly points: readonly ProviderUsageHistoryPoint[]
}

export interface ScopeImpactSummary {
  readonly runtimeIds: readonly string[]
  readonly laneIds: readonly string[]
  readonly keepers: readonly string[]
}

export interface EnrichedQuotaScope {
  readonly scope: ProviderUsageScope
  readonly key: string
  readonly displayName: string
  readonly primaryProviderId: string
  readonly group: QuotaGroupKey
  readonly usability: ScopeUsability
  readonly isUsable: boolean
  readonly credentialState: RuntimeCredentialState | null
  readonly creditBalances: readonly ScopeCreditBalance[]
  readonly creditFlags: readonly string[]
  readonly creditHighlights: readonly string[]
  readonly apiUnreportedKind: ApiUnreportedKind | null
  readonly hasBalanceApiNote: boolean
  readonly isLocalOnly: boolean
  readonly isResting: boolean
  readonly maxPct: number | null
  readonly soonestResetSec: number | null
  readonly classification: ReturnType<typeof classifyQuotaScope>
  readonly accountLines: readonly string[]
  readonly calls24h: ScopeCallSummary | null
  readonly windowBurns: readonly WindowBurnAnalysis[]
  readonly primaryCutoffBurn: WindowBurnAnalysis | null
  readonly history: ScopeHistorySummary | null
  readonly scopeRuntimes: readonly RuntimeResolution[]
  readonly impact: ScopeImpactSummary
}

export interface QuotaFilterCounts {
  readonly usable: number
  readonly credits: number
  readonly healthy_sub: number
  readonly api_ready: number
  readonly unusable: number
  readonly all: number
  readonly resting: number
}

function finiteNumber(val: unknown): number | null {
  return typeof val === 'number' && Number.isFinite(val) ? val : null
}

function nonNegativeInt(val: unknown): number {
  return typeof val === 'number' && Number.isFinite(val) && val >= 0 ? Math.trunc(val) : 0
}

/** Decode GET /api/v1/runtime/metrics without inventing numbers on unavailable or empty payloads. */
export function decodeRuntimeMetrics24h(raw: unknown): RuntimeMetrics24hSnapshot {
  if (!isJsonRecord(raw)) {
    return { state: 'unavailable', reason: 'runtime metrics payload unavailable' }
  }
  const history = raw.history
  if (!isJsonRecord(history)) {
    return { state: 'unavailable', reason: 'runtime metrics history absent' }
  }
  if (history.state !== 'ready') {
    const diag = isJsonRecord(history.decision_read) && typeof history.decision_read.cause === 'string'
      ? history.decision_read.cause
      : typeof history.state === 'string'
        ? history.state
        : 'unavailable'
    return { state: 'unavailable', reason: diag }
  }
  const rawRuntimes = Array.isArray(history.runtimes) ? history.runtimes : []
  const runtimes: RuntimeCallMetricRow[] = []
  for (const item of rawRuntimes) {
    if (!isJsonRecord(item)) continue
    const runtimeId = typeof item.runtime_id === 'string' && item.runtime_id.trim().length > 0
      ? item.runtime_id.trim()
      : null
    if (!runtimeId) continue
    runtimes.push({
      runtime_id: runtimeId,
      entry_count: nonNegativeInt(item.entry_count),
      success_count: nonNegativeInt(item.success_count),
      error_count: nonNegativeInt(item.error_count),
      total_tool_calls: nonNegativeInt(item.total_tool_calls),
      total_input_tokens: finiteNumber(item.total_input_tokens),
      total_output_tokens: finiteNumber(item.total_output_tokens),
      total_cache_read_tokens: finiteNumber(item.total_cache_read_tokens),
      total_cost_usd: finiteNumber(item.total_cost_usd),
      p50_latency_ms: finiteNumber(item.p50_latency_ms),
      p95_latency_ms: finiteNumber(item.p95_latency_ms),
    })
  }
  return {
    state: 'ready',
    windowMinutes: nonNegativeInt(history.window_minutes) || 1440,
    observedAt: finiteNumber(history.observed_at) ?? 0,
    attributedEntries: nonNegativeInt(history.attributed_entries),
    unattributedEntries: nonNegativeInt(history.unattributed_entries),
    runtimes,
  }
}

export function windowDurationSec(kind: ProviderUsageWindowKind): number | null {
  switch (kind.kind) {
    case 'five_hour':
      return 5 * 3600
    case 'seven_day':
      return 7 * 86_400
    case 'duration_minutes':
      return Number.isFinite(kind.minutes) && kind.minutes > 0 ? Math.round(kind.minutes * 60) : null
    case 'provider_label':
      return null
  }
}

export function utilizationToPct(u: ProviderUsageWindow['utilization'] | ProviderUsageHistoryPoint['utilization']): number | null {
  switch (u.unit) {
    case 'fraction':
      return Math.min(100, Math.max(0, u.value * 100))
    case 'percent':
      return Math.min(100, Math.max(0, u.value))
    case 'usd':
      return u.limit !== null && u.limit > 0 ? Math.min(100, Math.max(0, (u.value / u.limit) * 100)) : null
    case 'credit_balance':
      return u.total !== null && u.total > 0
        ? Math.min(100, Math.max(0, ((u.total - u.remaining) / u.total) * 100))
        : null
    case 'credit_unlimited':
    case 'credit_overage':
    case 'credit_retracted':
      return null
  }
}

export function formatDurationKo(seconds: number): string {
  if (!Number.isFinite(seconds) || seconds <= 0) return '1분 미만'
  if (seconds < 60) return `${Math.max(1, Math.round(seconds))}초`
  if (seconds < 3600) return `${Math.max(1, Math.floor(seconds / 60))}분`
  if (seconds < 86_400) {
    const hours = Math.floor(seconds / 3600)
    const mins = Math.floor((seconds % 3600) / 60)
    return mins > 0 ? `${hours}시간 ${mins}분` : `${hours}시간`
  }
  const days = Math.floor(seconds / 86_400)
  const hours = Math.floor((seconds % 86_400) / 3600)
  return hours > 0 ? `${days}일 ${hours}시간` : `${days}일`
}

export function analyzeWindowBurn(w: ProviderUsageWindow, nowUnix: number): WindowBurnAnalysis {
  const durationSec = windowDurationSec(w.window)
  const spent = isWindowCurrentlySpent(w, nowUnix)
  const utilizationPct = utilizationToPct(w.utilization)
  const resetsAtSec = typeof w.resets_at === 'number' && Number.isFinite(w.resets_at) && w.resets_at > 0
    ? w.resets_at
    : null
  const windowStartSec = durationSec !== null && resetsAtSec !== null
    ? resetsAtSec - durationSec
    : null
  // observed_at is the latest report of this window, not the moment it ran out:
  // the server replaces it on every newer report. This is "window start to last
  // observation", never "time to exhaustion".
  const elapsedSinceStartSec = windowStartSec !== null && durationSec !== null && w.observed_at >= windowStartSec
    ? Math.min(durationSec, Math.max(0, w.observed_at - windowStartSec))
    : null
  const remainingToResetSec = resetsAtSec !== null ? Math.max(0, resetsAtSec - nowUnix) : null
  const projectedTotalSec = !spent
    && utilizationPct !== null
    && utilizationPct >= 5
    && utilizationPct < 100
    && elapsedSinceStartSec !== null
    && elapsedSinceStartSec >= 60
    ? Math.round((elapsedSinceStartSec / utilizationPct) * 100)
    : null

  return {
    label: windowKindLabel(w.window),
    limitId: w.limit_id,
    durationSec,
    windowStartSec,
    observedAtSec: w.observed_at,
    resetsAtSec,
    spent,
    utilizationPct,
    elapsedSinceStartSec,
    remainingToResetSec,
    projectedTotalSec,
    source: w.source,
    role: w.role,
  }
}

function sumOptionalNumbers(values: readonly (number | null)[]): number | null {
  let sum = 0
  let seen = false
  for (const v of values) {
    if (typeof v === 'number' && Number.isFinite(v)) {
      sum += v
      seen = true
    }
  }
  return seen ? sum : null
}

/**
 * Match a resolved runtime to a quota scope by its server-emitted `quota_scope`
 * label when present (preventing healthy runtimes in one scope from masking a
 * blocked scope of the same `provider_id`), falling back to `provider_id` only
 * when a legacy runtime has no `quota_scope` and its provider identifies the scope.
 */
function runtimeMatchesQuotaScope(
  rt: RuntimeResolution,
  scope: ProviderUsageScope,
  providerIds: ReadonlySet<string>,
): boolean {
  const rtScope = rt.quota_scope?.trim() ?? ''
  if (rtScope !== '') {
    return rtScope === scope.scope
  }
  return providerIds.has(rt.provider_id)
}

function providersUniqueToScope(
  scope: ProviderUsageScope,
  resolvedRuntimes: readonly RuntimeResolution[],
  allScopes: readonly ProviderUsageScope[] | undefined,
): ReadonlySet<string> {
  // Provider IDs can identify a scope for runtimes without a label only
  // while no sibling scope or labeled runtime shares that provider.
  const exclusiveProviderIds = new Set<string>()
  for (const { id: pid } of scope.providers) {
    const sharedByOtherScope = allScopes !== undefined && allScopes.some(
      (other) =>
        other !== scope
        && (other.scope_id && scope.scope_id
          ? other.scope_id !== scope.scope_id
          : other.scope !== scope.scope)
        && other.providers.some((p) => p.id === pid),
    )
    if (sharedByOtherScope) continue
    const sharedByOtherRuntime = resolvedRuntimes.some((rt) => {
      if (rt.provider_id !== pid) return false
      const rtScope = rt.quota_scope?.trim() ?? ''
      return rtScope !== '' && rtScope !== scope.scope
    })
    if (sharedByOtherRuntime) continue
    exclusiveProviderIds.add(pid)
  }
  return exclusiveProviderIds
}

export function aggregateScopeCalls(
  scope: ProviderUsageScope,
  resolvedRuntimes: readonly RuntimeResolution[],
  metrics: RuntimeMetrics24hSnapshot | null,
  allScopes?: readonly ProviderUsageScope[],
): ScopeCallSummary | null {
  if (!metrics || metrics.state !== 'ready') return null
  const providerIds = new Set(scope.providers.map((p) => p.id))
  if (providerIds.size === 0) return null

  const runtimeById = new Map<string, RuntimeResolution>()
  for (const rt of resolvedRuntimes) {
    runtimeById.set(rt.id, rt)
  }

  const exclusiveProviderIds = providersUniqueToScope(scope, resolvedRuntimes, allScopes)

  const matched: RuntimeCallMetricRow[] = []
  for (const row of metrics.runtimes) {
    const mappedRuntime = runtimeById.get(row.runtime_id)
    if (mappedRuntime !== undefined) {
      if (runtimeMatchesQuotaScope(mappedRuntime, scope, exclusiveProviderIds)) {
        matched.push(row)
      }
      continue
    }
    // Retained rows can only belong to an exclusive legacy provider scope.
    for (const pid of exclusiveProviderIds) {
      if (scope.scope !== `provider:${pid}`) continue
      if (row.runtime_id.startsWith(`${pid}.`) || row.runtime_id.startsWith(`${pid}:`)) {
        matched.push(row)
        break
      }
    }
  }

  matched.sort((a, b) => (b.entry_count - a.entry_count) || a.runtime_id.localeCompare(b.runtime_id))
  return {
    calls: matched.reduce((acc, r) => acc + r.entry_count, 0),
    success: matched.reduce((acc, r) => acc + r.success_count, 0),
    errors: matched.reduce((acc, r) => acc + r.error_count, 0),
    toolCalls: matched.reduce((acc, r) => acc + r.total_tool_calls, 0),
    inputTokens: sumOptionalNumbers(matched.map((r) => r.total_input_tokens)),
    outputTokens: sumOptionalNumbers(matched.map((r) => r.total_output_tokens)),
    cacheReadTokens: sumOptionalNumbers(matched.map((r) => r.total_cache_read_tokens)),
    costUsd: sumOptionalNumbers(matched.map((r) => r.total_cost_usd)),
    runtimes: matched,
  }
}

export function summarizeScopeHistory(
  scope: ProviderUsageScope,
  history: ProviderUsageHistoryResponse | null,
): ScopeHistorySummary | null {
  if (!history || history.state !== 'ready' || !scope.scope_id) return null
  const points = history.points
    .filter((pt) => pt.scope_id === scope.scope_id)
    .sort((a, b) => b.observed_at - a.observed_at)
  if (points.length === 0) {
    return { days: history.days, observedDays: 0, exhaustedDays: 0, peakPct: null, points: [] }
  }
  const observedDaySet = new Set<string>()
  const exhaustedDaySet = new Set<string>()
  let peakPct: number | null = null
  for (const pt of points) {
    const dayKey = new Date(pt.observed_at * 1000).toISOString().slice(0, 10)
    observedDaySet.add(dayKey)
    if (isUtilizationSpent(pt.utilization) === true) {
      exhaustedDaySet.add(dayKey)
    }
    const pct = utilizationToPct(pt.utilization)
    if (pct !== null && (peakPct === null || pct > peakPct)) peakPct = pct
  }
  return {
    days: history.days,
    observedDays: observedDaySet.size,
    exhaustedDays: exhaustedDaySet.size,
    peakPct,
    points,
  }
}

export function computeScopeImpact(
  scope: ProviderUsageScope,
  runtimes: readonly RuntimeResolution[],
  lanes: readonly RuntimeLaneSnapshot[],
  assignments: readonly RuntimeAssignment[],
): ScopeImpactSummary {
  const providerIds = new Set(scope.providers.map((p) => p.id))
  const runtimeIds = runtimes
    .filter((rt) => runtimeMatchesQuotaScope(rt, scope, providerIds))
    .map((rt) => rt.id)
    .sort((a, b) => a.localeCompare(b))
  const runtimeIdSet = new Set(runtimeIds)

  const laneIds = lanes
    .filter((lane) => lane.declared && lane.runtime_ids.some((id) => runtimeIdSet.has(id)))
    .map((lane) => lane.id)
    .sort((a, b) => a.localeCompare(b))
  const laneIdSet = new Set(laneIds)

  const keepers = assignments
    .filter((a) => {
      if (a.resolved.kind === 'lane' && a.resolved.id !== null) {
        return laneIdSet.has(a.resolved.id) || runtimeIdSet.has(a.resolved.id)
      }
      return false
    })
    .map((a) => a.keeper)
    .sort((a, b) => a.localeCompare(b))

  return { runtimeIds, laneIds, keepers }
}

function soonestFutureReset(scope: ProviderUsageScope, nowUnix: number): number | null {
  let soonest: number | null = null
  for (const w of scope.windows) {
    if (typeof w.resets_at !== 'number' || !Number.isFinite(w.resets_at) || w.resets_at <= nowUnix) continue
    if (soonest === null || w.resets_at < soonest) soonest = w.resets_at
  }
  return soonest
}

export function runtimeBlockReason(rt: RuntimeResolution, nowUnix: number): UnusableReason | null {
  const liveness = runtimeLivenessBlock(rt, nowUnix)
  if (liveness?.kind === 'credential_refused') return 'credential_refused'
  if (rt.quota_rest !== null && rt.quota_rest.until > nowUnix) {
    return rt.quota_rest.cause === 'payment_refused' ? 'payment_refused' : 'exhausted_resting'
  }
  if (liveness?.kind === 'rate_limited') return 'exhausted_resting'
  return null
}

function credentialStateRank(state: RuntimeCredentialState): number {
  switch (state) {
    case 'configured':
      return 0
    case 'not_required':
      return 1
    case 'client_managed':
      return 2
    case 'person_scoped':
      return 3
    case 'missing':
      return 4
    case 'unconfigured':
      return 5
  }
}

function resolveScopeCredentialState(
  scope: ProviderUsageScope,
  scopeRuntimes: readonly RuntimeResolution[],
): RuntimeCredentialState | null {
  if (scope.credential_state !== undefined) return scope.credential_state
  let best: RuntimeCredentialState | null = null
  for (const rt of scopeRuntimes) {
    const cs = rt.credential_state
    if (cs === undefined) continue
    if (best === null || credentialStateRank(cs) < credentialStateRank(best)) {
      best = cs
    }
  }
  return best
}

function extractScopeCreditBalances(
  scope: ProviderUsageScope,
  nowUnix: number,
): readonly ScopeCreditBalance[] {
  const balances: ScopeCreditBalance[] = []
  for (const w of scope.windows) {
    const u = w.utilization
    if (u.unit !== 'credit_balance') continue
    if (isWindowCurrentlySpent(w, nowUnix) || u.remaining <= 0) continue
    const currency = canonicalizeCurrency(u.currency || 'USD')
    balances.push({
      remaining: u.remaining,
      total: u.total,
      currency,
      label: formatCreditBalance(u.remaining, u.total, currency),
    })
  }
  return balances
}

function extractCreditFlags(scope: ProviderUsageScope): readonly string[] {
  const flags: string[] = []
  let hasUnlimited = false
  let overageInUse: boolean | null = null
  for (const w of scope.windows) {
    if (w.utilization.unit === 'credit_unlimited') hasUnlimited = true
    if (w.utilization.unit === 'credit_overage') {
      overageInUse = (overageInUse ?? false) || w.utilization.in_use
    }
  }
  if (hasUnlimited) flags.push('무제한 크레딧')
  if (overageInUse !== null) {
    flags.push(overageInUse ? '추가 크레딧 사용 중' : '추가 크레딧 활성')
  }
  return flags
}

function computeScopeUsability(params: {
  readonly credentialState: RuntimeCredentialState | null
  readonly classification: ReturnType<typeof classifyQuotaScope>
  readonly scopeRuntimes: readonly RuntimeResolution[]
  readonly isResting: boolean
  readonly nowUnix: number
}): ScopeUsability {
  const { credentialState, classification, scopeRuntimes, isResting, nowUnix } = params

  if (credentialState === 'missing') {
    return { kind: 'unusable', reason: 'missing_credential' }
  }
  if (credentialState === 'unconfigured') {
    return { kind: 'unusable', reason: 'unconfigured' }
  }

  if (scopeRuntimes.length > 0) {
    const reasons = scopeRuntimes.map((rt) => runtimeBlockReason(rt, nowUnix))
    if (reasons.every((r): r is UnusableReason => r !== null)) {
      if (reasons.includes('credential_refused')) {
        return { kind: 'unusable', reason: 'credential_refused' }
      }
      if (reasons.includes('payment_refused')) {
        return { kind: 'unusable', reason: 'payment_refused' }
      }
      return { kind: 'unusable', reason: 'exhausted_resting' }
    }
  } else if (isResting) {
    return { kind: 'unusable', reason: 'exhausted_resting' }
  }

  if (classification.kind === 'exhausted_zero') {
    return { kind: 'unusable', reason: 'exhausted_resting' }
  }
  if (classification.kind === 'amount') {
    return { kind: 'usable_credit' }
  }
  if (classification.kind === 'overage') {
    return { kind: 'usable_overage', inUse: classification.inUse }
  }
  if (classification.kind === 'subscription_zero') {
    return { kind: 'usable_subscription' }
  }
  return { kind: 'usable_api_unreported' }
}

function resolveApiUnreportedKind(params: {
  readonly usability: ScopeUsability
  readonly classification: ReturnType<typeof classifyQuotaScope>
  readonly credentialState: RuntimeCredentialState | null
  readonly isLocalOnly: boolean
}): ApiUnreportedKind | null {
  const { usability, classification, credentialState, isLocalOnly } = params
  if (usability.kind !== 'usable_api_unreported') return null
  if (classification.kind === 'spend') return 'spend_only'
  if (isLocalOnly) return 'local_runtime'
  if (credentialState === 'client_managed') return 'client_managed'
  if (credentialState === 'person_scoped') return 'person_scoped'
  return 'no_balance_api'
}

function usabilityToGroup(usability: ScopeUsability): QuotaGroupKey {
  switch (usability.kind) {
    case 'usable_credit':
    case 'usable_overage':
      return 'credits'
    case 'usable_subscription':
      return 'healthy_sub'
    case 'usable_api_unreported':
      return 'api_ready'
    case 'unusable':
      return 'unusable'
  }
}

export function summarizeCreditBalanceEntries(
  items: readonly EnrichedQuotaScope[],
): readonly CurrencyBalanceTotal[] {
  const totals = new Map<string, number>()
  for (const item of items) {
    if (!item.isUsable) continue
    for (const bal of item.creditBalances) {
      if (!Number.isFinite(bal.remaining) || bal.remaining <= 0) continue
      const currency = canonicalizeCurrency(bal.currency)
      totals.set(currency, (totals.get(currency) ?? 0) + bal.remaining)
    }
  }
  return [...totals.entries()]
    .sort(([a], [b]) => {
      if (a === 'USD' && b !== 'USD') return -1
      if (b === 'USD' && a !== 'USD') return 1
      return a.localeCompare(b)
    })
    .map(([currency, sum]) => ({
      currency,
      formatted: formatCreditAmount(sum, currency),
    }))
}

export function summarizeCreditBalancesByCurrency(
  items: readonly EnrichedQuotaScope[],
): readonly string[] {
  return summarizeCreditBalanceEntries(items).map((entry) => entry.formatted)
}

export function enrichQuotaScopes(params: {
  readonly scopes: readonly ProviderUsageScope[]
  readonly restingProviders: ReadonlySet<string>
  readonly accountEmails: ReadonlyMap<string, SetupAccountEmail>
  readonly runtimes: readonly RuntimeResolution[]
  readonly lanes: readonly RuntimeLaneSnapshot[]
  readonly assignments: readonly RuntimeAssignment[]
  readonly metrics24h: RuntimeMetrics24hSnapshot | null
  readonly history: ProviderUsageHistoryResponse | null
  readonly nowUnix: number
}): readonly EnrichedQuotaScope[] {
  const {
    scopes,
    restingProviders,
    accountEmails,
    runtimes,
    lanes,
    assignments,
    metrics24h,
    history,
    nowUnix,
  } = params

  return scopes.map((scope, idx) => {
    const exclusiveProviderIds = providersUniqueToScope(scope, runtimes, scopes)
    const scopeRuntimes = runtimes.filter((rt) => runtimeMatchesQuotaScope(rt, scope, exclusiveProviderIds))
    const classification = classifyQuotaScope(scope, nowUnix)
    const isResting = scopeRuntimes.length > 0
      ? scopeRuntimes.some((rt) => runtimeBlockReason(rt, nowUnix) !== null)
      : [...exclusiveProviderIds].some((pid) => restingProviders.has(pid))
    const maxPct = maxUtilizationPct(scope, nowUnix)
    const credentialState = resolveScopeCredentialState(scope, scopeRuntimes)
    const usability = computeScopeUsability({
      credentialState,
      classification,
      scopeRuntimes,
      isResting,
      nowUnix,
    })
    const isUsable = isScopeUsable(usability)
    const group = usabilityToGroup(usability)
    const creditBalances = extractScopeCreditBalances(scope, nowUnix)
    const creditFlags = extractCreditFlags(scope)
    const creditHighlights = [...creditBalances.map((b) => b.label), ...creditFlags]
    const isLocalOnly =
      (scopeRuntimes.length > 0 && scopeRuntimes.every((rt) => rt.is_local))
      || (credentialState === 'not_required' && scopeRuntimes.length === 0)
    const apiUnreportedKind = resolveApiUnreportedKind({
      usability,
      classification,
      credentialState,
      isLocalOnly,
    })
    const hasBalanceApiNote = apiUnreportedKind === 'no_balance_api'

    const displayName = scope.providers.length > 0
      ? scope.providers.map((p) => p.display_name || p.id).join(' · ')
      : (scope.scope_id || scope.scope)
    const primaryProviderId = scope.providers[0]?.id ?? scope.scope_id ?? scope.scope
    const accountLines = scope.providers
      .map((p) => formatAccountEmailEntry(accountEmails.get(p.id)))
      .filter((line): line is string => line !== null)
    const windowBurns = scope.windows.map((w) => analyzeWindowBurn(w, nowUnix))
    const spentBurnsWithElapsed = windowBurns
      .filter((b) => b.spent && b.elapsedSinceStartSec !== null)
      .sort((a, b) => (a.durationSec ?? Number.MAX_SAFE_INTEGER) - (b.durationSec ?? Number.MAX_SAFE_INTEGER))
    const primaryCutoffBurn = spentBurnsWithElapsed[0] ?? null

    return {
      scope,
      key: `${scope.scope}-${idx}`,
      displayName,
      primaryProviderId,
      group,
      usability,
      isUsable,
      credentialState,
      creditBalances,
      creditFlags,
      creditHighlights,
      apiUnreportedKind,
      hasBalanceApiNote,
      isLocalOnly,
      isResting,
      maxPct,
      soonestResetSec: soonestFutureReset(scope, nowUnix),
      classification,
      accountLines,
      calls24h: aggregateScopeCalls(scope, runtimes, metrics24h, scopes),
      windowBurns,
      primaryCutoffBurn,
      history: summarizeScopeHistory(scope, history),
      scopeRuntimes,
      impact: computeScopeImpact(scope, scopeRuntimes, lanes, assignments),
    }
  })
}

export function countQuotaFilters(items: readonly EnrichedQuotaScope[]): QuotaFilterCounts {
  let usable = 0
  let credits = 0
  let healthy_sub = 0
  let api_ready = 0
  let unusable = 0
  let resting = 0
  for (const item of items) {
    if (item.isUsable) usable += 1
    if (item.group === 'credits') credits += 1
    else if (item.group === 'healthy_sub') healthy_sub += 1
    else if (item.group === 'api_ready') api_ready += 1
    else unusable += 1
    if (item.isResting) resting += 1
  }
  return { usable, credits, healthy_sub, api_ready, unusable, all: items.length, resting }
}

function groupRank(g: QuotaGroupKey): number {
  switch (g) {
    case 'credits':
      return 0
    case 'healthy_sub':
      return 1
    case 'api_ready':
      return 2
    case 'unusable':
      return 3
  }
}

function compareNullableAsc(a: number | null, b: number | null): number {
  if (a !== null && b !== null) return a - b
  if (a !== null) return -1
  if (b !== null) return 1
  return 0
}

function compareNullableDesc(a: number | null, b: number | null): number {
  if (a !== null && b !== null) return b - a
  if (a !== null) return -1
  if (b !== null) return 1
  return 0
}

export function compareDefaultQuotaScopeOrder(a: EnrichedQuotaScope, b: EnrichedQuotaScope): number {
  const rankDiff = groupRank(a.group) - groupRank(b.group)
  if (rankDiff !== 0) return rankDiff
  switch (a.group) {
    case 'credits': {
      const aHasBalance = a.creditBalances.length > 0 ? 0 : 1
      const bHasBalance = b.creditBalances.length > 0 ? 0 : 1
      return (aHasBalance - bHasBalance) || a.displayName.localeCompare(b.displayName)
    }
    case 'healthy_sub':
      return compareNullableAsc(a.maxPct, b.maxPct) || a.displayName.localeCompare(b.displayName)
    case 'api_ready':
      return compareNullableDesc(a.calls24h?.calls ?? null, b.calls24h?.calls ?? null)
        || a.displayName.localeCompare(b.displayName)
    case 'unusable':
      return compareNullableAsc(a.soonestResetSec, b.soonestResetSec)
        || a.displayName.localeCompare(b.displayName)
  }
}

export function compareQuotaScopes(
  a: EnrichedQuotaScope,
  b: EnrichedQuotaScope,
  sort: QuotaScopeSort,
): number {
  switch (sort) {
    case 'util_desc':
      return compareNullableDesc(a.maxPct, b.maxPct) || a.displayName.localeCompare(b.displayName)
    case 'util_asc':
      return compareNullableAsc(a.maxPct, b.maxPct) || a.displayName.localeCompare(b.displayName)
    case 'reset_soon':
      return compareNullableAsc(a.soonestResetSec, b.soonestResetSec) || a.displayName.localeCompare(b.displayName)
    case 'calls_desc':
      return compareNullableDesc(a.calls24h?.calls ?? null, b.calls24h?.calls ?? null)
        || a.displayName.localeCompare(b.displayName)
    case 'name':
      return a.displayName.localeCompare(b.displayName) || a.scope.scope.localeCompare(b.scope.scope)
    case 'default':
    default:
      return compareDefaultQuotaScopeOrder(a, b)
  }
}

export function filterAndSortQuotaScopes(
  items: readonly EnrichedQuotaScope[],
  opts: {
    readonly filter: QuotaScopeFilter
    readonly sort: QuotaScopeSort
    readonly query: string
  },
): readonly EnrichedQuotaScope[] {
  const needle = opts.query.trim().toLowerCase()
  const filtered = items.filter((item) => {
    // When searching on the default 'usable' tab, include unusable scopes so
    // operators can directly search for missing/refused/exhausted providers.
    if (opts.filter === 'usable' && needle.length === 0 && !item.isUsable) return false
    if (opts.filter === 'credits' && item.group !== 'credits') return false
    if (opts.filter === 'healthy_sub' && item.group !== 'healthy_sub') return false
    if (opts.filter === 'api_ready' && item.group !== 'api_ready') return false
    if (opts.filter === 'unusable' && item.group !== 'unusable') return false
    if (needle.length > 0) {
      const haystacks = [
        item.displayName,
        item.scope.scope,
        ...item.scope.providers.map((p) => p.id),
        ...item.scope.providers.map((p) => p.display_name),
        ...item.accountLines,
        ...item.creditHighlights,
        ...(item.apiUnreportedKind !== null ? [apiUnreportedBadgeLabel(item.apiUnreportedKind)] : []),
        ...item.impact.keepers,
        ...item.impact.laneIds,
        ...(item.usability.kind === 'unusable' ? [unusableReasonLabel(item.usability.reason)] : []),
      ]
      if (!haystacks.some((h) => h.toLowerCase().includes(needle))) return false
    }
    return true
  })

  return [...filtered].sort((a, b) => compareQuotaScopes(a, b, opts.sort))
}
