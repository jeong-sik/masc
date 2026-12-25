import { isUtilizationSpent, isWindowCurrentlySpent } from '../../lib/quota-window'
import { modelAccountPath, ROUTE } from '../../routes/paths'
import { holdsCallsBack } from './standing-view'
import {
  canonicalizeCurrency,
  classifyQuotaScope,
  formatCreditBalance,
  isWindowResetElapsed,
  maxUtilizationPct,
  windowResetForDisplay,
  type ProviderUsageHistoryPoint,
  type ProviderCredentialSource,
  type ProviderUsageHistoryResponse,
  type ProviderUsageScope,
  type ProviderUsageWindow,
  type ProviderUsageWindowKind,
  type RuntimeAssignment,
  type RuntimeCredentialState,
  type RuntimeStanding,
  type RuntimeLaneSnapshot,
  type RuntimeResolution,
} from './types'

export type QuotaGroupKey = 'credits' | 'healthy_sub' | 'api_ready' | 'unusable'

export type ApiUnreportedKind =
  | 'local_runtime'
  | 'balance_unreported'
  | 'client_managed'
  | 'person_scoped'
  | 'spend_only'

export type ScopeUsability =
  | { readonly kind: 'usable_credit' }
  | { readonly kind: 'usable_overage'; readonly inUse: boolean }
  | { readonly kind: 'usable_subscription' }
  | { readonly kind: 'usable_api_unreported' }
  /** The server's standing blocks the account or defers it (D4): its
   *  calls go after other candidates' or fail. */
  | { readonly kind: 'held_back'; readonly standing: RuntimeStanding }
  /** No runtime of the runtime document uses the account: the server sends
   *  no standing (D4), and no Keeper can call it. Only its records remain. */
  | { readonly kind: 'no_runtime' }

export interface ScopeCreditBalance {
  readonly remaining: number
  readonly total: number | null
  readonly currency: string
  readonly label: string
}

export function isScopeUsable(usability: ScopeUsability): boolean {
  switch (usability.kind) {
    case 'usable_credit':
    case 'usable_overage':
    case 'usable_subscription':
    case 'usable_api_unreported':
      return true
    case 'held_back':
    case 'no_runtime':
      return false
  }
}

export function apiUnreportedBadgeLabel(kind: ApiUnreportedKind): string {
  switch (kind) {
    case 'local_runtime':
      return '로컬 실행'
    case 'balance_unreported':
      return '잔액 미확인'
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
      return '로컬 서버에서 직접 실행되는 모델입니다 (원격 크레딧·할당량 없음).'
    case 'balance_unreported':
      return '조회된 잔액 정보가 없습니다.'
    case 'client_managed':
      return '클라이언트 OAuth/CLI 로그인을 사용합니다. 첫 호출 또는 폴링 이후 사용량 창이 표시됩니다.'
    case 'person_scoped':
      return '다중 계정 모드에서는 로그인한 사용자별 자격 증명을 사용합니다.'
    case 'spend_only':
      return '남은 잔액 한도 없이 누적 사용 금액만 보고되는 API 키입니다.'
  }
}

/** Where an account's credential lives, in the words an operator searches
 *  for: the environment variable, the key file, the client login home, or the
 *  runtime.toml provider row. Never the credential itself. */
export function credentialSourceLabel(source: ProviderCredentialSource): string {
  switch (source.kind) {
    case 'env':
      return `환경 변수 ${source.name}`
    case 'file':
      return `키 파일 ${source.path}`
    case 'official_client_home':
      return `${source.client} 로그인 ${source.home}`
    case 'provider_row':
      return `runtime.toml [providers.${source.provider}]`
  }
}

export interface WindowBurnAnalysis {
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

/** The models screen with this account in sight. An account is called there by the provider of its models. */
export function modelsPathOf(scope: ProviderUsageScope): string {
  const [provider] = scope.providers
  return provider === undefined ? ROUTE.models : modelAccountPath(provider.id)
}

export interface EnrichedQuotaScope {
  readonly scope: ProviderUsageScope
  readonly key: string
  readonly displayName: string
  readonly primaryProviderId: string
  readonly group: QuotaGroupKey
  readonly usability: ScopeUsability
  readonly isUsable: boolean
  readonly credentialState: RuntimeCredentialState
  readonly credentialSourceLabel: string
  readonly creditBalances: readonly ScopeCreditBalance[]
  readonly creditFlags: readonly string[]
  readonly creditHighlights: readonly string[]
  readonly apiUnreportedKind: ApiUnreportedKind | null
  readonly isLocalOnly: boolean
  readonly maxPct: number | null
  readonly classification: ReturnType<typeof classifyQuotaScope>
  readonly accountLines: readonly string[]
  readonly windowBurns: readonly WindowBurnAnalysis[]
  readonly primaryCutoffBurn: WindowBurnAnalysis | null
  readonly history: ScopeHistorySummary | null
  readonly scopeRuntimes: readonly RuntimeResolution[]
  readonly impact: ScopeImpactSummary
}

export function windowDurationSec(kind: ProviderUsageWindowKind): number | null {
  switch (kind.kind) {
    case 'five_hour':
      return 5 * 3600
    case 'seven_day':
      return 7 * 86_400
    case 'duration_minutes':
      return Number.isFinite(kind.minutes) && kind.minutes > 0 ? Math.round(kind.minutes * 60) : null
    case 'own_limit':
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
  const resetsAtSec = windowResetForDisplay(w, nowUnix)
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

export function summarizeScopeHistory(
  scope: ProviderUsageScope,
  history: ProviderUsageHistoryResponse | null,
): ScopeHistorySummary | null {
  if (!history || history.state !== 'ready') return null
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
    // The server keeps one report per UTC day and starts its window at UTC
    // midnight, so days are counted in UTC: the browser's days would merge
    // two of its days or split one (RFC D11).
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

/** The lanes and Keepers that reach this account through its runtimes, as
 *  `enrichQuotaScopes` joins them: the ids the accounts read lists that the
 *  runtime document holds. The drawer and the card count the same runtimes. */
export function computeScopeImpact(
  scopeRuntimes: readonly RuntimeResolution[],
  lanes: readonly RuntimeLaneSnapshot[],
  assignments: readonly RuntimeAssignment[],
): ScopeImpactSummary {
  const runtimeIds = scopeRuntimes.map((rt) => rt.id).sort((a, b) => a.localeCompare(b))
  const runtimeIdSet = new Set(runtimeIds)

  const laneIds = lanes
    .filter((lane) => lane.runtime_ids.some((id) => runtimeIdSet.has(id)))
    .map((lane) => lane.id)
    .sort((a, b) => a.localeCompare(b))
  const laneIdSet = new Set(laneIds)

  const keepers = assignments
    .filter((a) => a.resolved.kind === 'lane' && laneIdSet.has(a.resolved.id))
    .map((a) => a.keeper)
    .sort((a, b) => a.localeCompare(b))

  return { runtimeIds, laneIds, keepers }
}

function extractScopeCreditBalances(
  scope: ProviderUsageScope,
  nowUnix: number,
): readonly ScopeCreditBalance[] {
  const balances: ScopeCreditBalance[] = []
  for (const w of scope.windows) {
    const u = w.utilization
    if (u.unit !== 'credit_balance') continue
    if (isWindowCurrentlySpent(w, nowUnix) || isWindowResetElapsed(w, nowUnix) || u.remaining <= 0) continue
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

function extractCreditFlags(scope: ProviderUsageScope, nowUnix: number): readonly string[] {
  const flags: string[] = []
  let hasUnlimited = false
  let overageInUse: boolean | null = null
  for (const w of scope.windows) {
    if (w.utilization.unit === 'credit_unlimited') hasUnlimited = true
    if (w.utilization.unit === 'credit_overage') {
      // An overage read in use before its reset is enabled, not known in use
      // (as classifyQuotaScope reads it).
      overageInUse = (overageInUse ?? false) || (w.utilization.in_use && !isWindowResetElapsed(w, nowUnix))
    }
  }
  if (hasUnlimited) flags.push('무제한 크레딧')
  if (overageInUse !== null) {
    flags.push(overageInUse ? '추가 크레딧 사용 중' : '추가 크레딧 활성')
  }
  return flags
}

function computeScopeUsability(params: {
  readonly standing: RuntimeStanding | null
  readonly classification: ReturnType<typeof classifyQuotaScope>
}): ScopeUsability {
  const { standing, classification } = params
  if (standing === null) return { kind: 'no_runtime' }
  if (holdsCallsBack(standing)) {
    return { kind: 'held_back', standing }
  }
  // A spent window or balance is a limit the limits tab draws; only the
  // server's standing says whether calls are held back (D4).
  if (classification.kind === 'exhausted_zero') {
    return { kind: 'usable_subscription' }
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
  readonly credentialState: RuntimeCredentialState
  readonly isLocalOnly: boolean
}): ApiUnreportedKind | null {
  const { usability, classification, credentialState, isLocalOnly } = params
  if (usability.kind !== 'usable_api_unreported') return null
  if (classification.kind === 'spend') return 'spend_only'
  if (isLocalOnly) return 'local_runtime'
  if (credentialState === 'client_managed') return 'client_managed'
  if (credentialState === 'person_scoped') return 'person_scoped'
  return 'balance_unreported'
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
    case 'held_back':
    case 'no_runtime':
      return 'unusable'
  }
}

/** Joins each account to the runtimes the accounts read lists for it
 *  (`runtime_ids`). A listed id the runtime document does not hold (the two
 *  documents are two reads) joins nothing. */
export function enrichQuotaScopes(params: {
  readonly scopes: readonly ProviderUsageScope[]
  readonly accountEmails: ReadonlyMap<string, string>
  readonly runtimes: readonly RuntimeResolution[]
  readonly lanes: readonly RuntimeLaneSnapshot[]
  readonly assignments: readonly RuntimeAssignment[]
  readonly history: ProviderUsageHistoryResponse | null
  readonly nowUnix: number
}): readonly EnrichedQuotaScope[] {
  const {
    scopes,
    accountEmails,
    runtimes,
    lanes,
    assignments,
    history,
    nowUnix,
  } = params

  return scopes.map((scope) => {
    const runtimeIds = new Set(scope.runtime_ids)
    const scopeRuntimes = runtimes.filter((rt) => runtimeIds.has(rt.id))
    const classification = classifyQuotaScope(scope, nowUnix)
    const maxPct = maxUtilizationPct(scope, nowUnix)
    const credentialState = scope.credential_state
    const sourceLabel = credentialSourceLabel(scope.credential_source)
    const usability = computeScopeUsability({ standing: scope.standing, classification })
    const isUsable = isScopeUsable(usability)
    const group = usabilityToGroup(usability)
    const creditBalances = extractScopeCreditBalances(scope, nowUnix)
    const creditFlags = extractCreditFlags(scope, nowUnix)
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

    const displayName = scope.providers.length > 0
      ? scope.providers.map((p) => p.display_name || p.id).join(' · ')
      : sourceLabel
    const primaryProviderId = scope.providers[0]?.id ?? scope.scope_id
    const accountLines = scope.providers
      .map((p) => accountEmails.get(p.id))
      .filter((login) => login !== undefined)
    const windowBurns = scope.windows.map((w) => analyzeWindowBurn(w, nowUnix))
    const spentBurnsWithElapsed = windowBurns
      .filter((b) => b.spent && b.elapsedSinceStartSec !== null)
      .sort((a, b) => (a.durationSec ?? Number.MAX_SAFE_INTEGER) - (b.durationSec ?? Number.MAX_SAFE_INTEGER))
    const primaryCutoffBurn = spentBurnsWithElapsed[0] ?? null

    return {
      scope,
      // `scope` is renumbered per response; `scope_id` names the same account
      // in every response.
      key: scope.scope_id,
      displayName,
      primaryProviderId,
      group,
      usability,
      isUsable,
      credentialState,
      credentialSourceLabel: sourceLabel,
      creditBalances,
      creditFlags,
      creditHighlights,
      apiUnreportedKind,
      isLocalOnly,
      maxPct,
      classification,
      accountLines,
      windowBurns,
      primaryCutoffBurn,
      history: summarizeScopeHistory(scope, history),
      scopeRuntimes,
      impact: computeScopeImpact(scopeRuntimes, lanes, assignments),
    }
  })
}
