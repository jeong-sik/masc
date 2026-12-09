/**
 * Pure projections for Runtime · Quotas overview:
 * - Fleet & Keeper work readiness (`computeFleetReadiness`)
 * - Provider-pool grouped quota availability (`buildProviderPoolView`), trusting
 *   `EnrichedQuotaScope.isUsable` (from `classifyQuotaScope` & runtime standing),
 *   keeping each account's windows together, and collapsing multi-account official
 *   client logins without raw connection-hash spam.
 * - Live admission slot pools (`poolView`).
 *
 * The clock is passed explicitly (`nowUnix`), so every function here is pure.
 */

import type { ProviderAdmissionPool } from '../../api/schemas/runtime-resolved'
import { formatReleaseSummary } from './quota-rest-groups'
import {
  unusableReasonLabel,
  utilizationToPct,
  windowDurationSec,
  type EnrichedQuotaScope,
} from './quota-scope-view'
import { runtimeLivenessBlock } from './runtime-liveness'
import {
  formatCreditBalance,
  formatUsd,
  isWindowResetElapsed,
  type ProviderCredentialSource,
  type ProviderUsageScope,
  type ProviderUsageWindow,
  type ProviderUsageWindowKind,
  type RuntimeAssignment,
  type RuntimeLaneSnapshot,
  type RuntimeResolution,
  type RuntimeResolvedPayload,
  type SetupAccountEmail,
} from './types'

const UNMETERED_SORT_SENTINEL = 101

// ── 지금 쓸 수 있는 런타임 & Keeper 가동 상태 ──

/** Whether a runtime can answer now, and if not, the first reason in this
 *  order: no key, a refused key, a quota rest in force, a live rate limit. */
export type RuntimeStanding = 'usable' | 'resting' | 'rate_limited' | 'credential_refused' | 'no_key'

/** The order the summary bar lays its segments in. */
export const RUNTIME_STANDINGS: readonly RuntimeStanding[] = [
  'usable',
  'resting',
  'rate_limited',
  'credential_refused',
  'no_key',
]

export function runtimeStanding(rt: RuntimeResolution, nowUnix: number): RuntimeStanding {
  switch (rt.credential_state) {
    case 'missing':
    case 'unconfigured':
      return 'no_key'
    case 'configured':
    case 'not_required':
    case 'client_managed':
    case 'person_scoped':
    case undefined:
      break
  }
  const block = runtimeLivenessBlock(rt, nowUnix)
  if (block?.kind === 'credential_refused') return 'credential_refused'
  // A rest whose end has passed on this page's clock is over; the next read
  // drops it.
  if (rt.quota_rest !== null && rt.quota_rest.until > nowUnix) return 'resting'
  if (block?.kind === 'rate_limited') return 'rate_limited'
  return 'usable'
}

export interface StandingSegment {
  readonly standing: RuntimeStanding
  readonly runtimeIds: readonly string[]
}

/** One population of runtimes split by standing. Every standing has a
 *  segment, empty ones included, in {@link RUNTIME_STANDINGS} order. */
export interface StandingSplit {
  readonly total: number
  readonly segments: readonly StandingSegment[]
}

export function splitStandings(runtimes: readonly RuntimeResolution[], nowUnix: number): StandingSplit {
  const ids: Record<RuntimeStanding, string[]> = {
    usable: [],
    resting: [],
    rate_limited: [],
    credential_refused: [],
    no_key: [],
  }
  for (const rt of runtimes) ids[runtimeStanding(rt, nowUnix)].push(rt.id)
  return {
    total: runtimes.length,
    segments: RUNTIME_STANDINGS.map((standing) => ({
      standing,
      runtimeIds: [...ids[standing]].sort(),
    })),
  }
}

export function standingCount(split: StandingSplit, standing: RuntimeStanding): number {
  return split.segments.find((segment) => segment.standing === standing)?.runtimeIds.length ?? 0
}

/** The runtimes some Keeper's lane walks. An assignment to a bare runtime
 *  resolves to a lane that holds it alone, so the lanes cover both. */
export function keeperRuntimeIds(
  lanes: readonly RuntimeLaneSnapshot[],
  assignments: readonly RuntimeAssignment[],
): ReadonlySet<string> {
  const laneRuntimes = new Map(lanes.map((lane) => [lane.id, lane.runtime_ids]))
  const ids = new Set<string>()
  for (const assignment of assignments) {
    const target = assignment.resolved
    switch (target.kind) {
      case 'lane':
        if (target.id === null) break
        for (const id of laneRuntimes.get(target.id) ?? []) ids.add(id)
        break
      case 'missing':
      case 'unavailable':
        break
    }
  }
  return ids
}

export type ReadinessVerdict = 'ready' | 'degraded' | 'blocked' | 'empty'

export interface BlockedKeeperInfo {
  readonly keeper: string
  readonly reason: RuntimeStanding
  readonly soonestRecoveryAt: number | null
}

export interface FleetReadinessSummary {
  readonly verdict: ReadinessVerdict
  readonly keeperSplit: StandingSplit
  readonly allSplit: StandingSplit
  readonly keeperIds: ReadonlySet<string>
  readonly totalKeepers: number
  readonly runnableKeepers: readonly string[]
  readonly blockedKeepers: readonly BlockedKeeperInfo[]
  readonly unassignedKeepers: readonly string[]
  readonly soonestBlockedRecoveryAt: number | null
}

/** When a single blocked runtime is expected to accept calls again.
 *  Auth/config blocks do not auto-recover on a timer (`null`).
 *  Conjunctive active blocks on the SAME runtime require `Math.max`. */
function runtimeRecoveryAt(rt: RuntimeResolution, nowUnix: number): number | null {
  if (rt.credential_state === 'missing' || rt.credential_state === 'unconfigured') return null
  const block = runtimeLivenessBlock(rt, nowUnix)
  if (block?.kind === 'credential_refused') return null

  let latest: number | null = null
  if (rt.quota_rest !== null && Number.isFinite(rt.quota_rest.until) && rt.quota_rest.until > nowUnix) {
    if (rt.quota_rest.cause === 'payment_refused') return null
    latest = rt.quota_rest.until
  }
  if (block?.kind === 'rate_limited') {
    if (block.resetsAt === null || !Number.isFinite(block.resetsAt)) return null
    if (block.resetsAt > nowUnix) {
      latest = latest === null ? block.resetsAt : Math.max(latest, block.resetsAt)
    }
  }
  return latest
}

export function computeFleetReadiness(
  resolved: RuntimeResolvedPayload,
  nowUnix: number,
): FleetReadinessSummary {
  const runtimes = resolved.runtimes
  const runtimeById = new Map(runtimes.map((rt) => [rt.id, rt]))
  const laneById = new Map(resolved.lanes.map((lane) => [lane.id, lane]))
  const keeperIds = keeperRuntimeIds(resolved.lanes, resolved.assignments)
  const allSplit = splitStandings(runtimes, nowUnix)
  const keeperSplit = splitStandings(
    runtimes.filter((rt) => keeperIds.has(rt.id)),
    nowUnix,
  )

  const runnableKeepers: string[] = []
  const blockedKeepers: BlockedKeeperInfo[] = []
  const unassignedKeepers: string[] = []
  let soonestBlockedRecoveryAt: number | null = null

  for (const assignment of resolved.assignments) {
    const target = assignment.resolved
    if (target.kind !== 'lane' || target.id === null) {
      unassignedKeepers.push(assignment.keeper)
      continue
    }
    const lane = laneById.get(target.id)
    const candidateIds = lane !== undefined ? lane.runtime_ids : []
    const candidates = candidateIds
      .map((id) => runtimeById.get(id))
      .filter((rt): rt is RuntimeResolution => rt !== undefined)
    if (candidates.length === 0) {
      unassignedKeepers.push(assignment.keeper)
      continue
    }
    const standings = candidates.map((rt) => runtimeStanding(rt, nowUnix))
    if (standings.includes('usable')) {
      runnableKeepers.push(assignment.keeper)
      continue
    }
    // Disjunctive across distinct lane candidates: lane recovers once the earliest candidate lifts.
    let soonest: number | null = null
    for (const rt of candidates) {
      const rec = runtimeRecoveryAt(rt, nowUnix)
      if (rec !== null && (soonest === null || rec < soonest)) soonest = rec
    }
    if (soonest !== null && (soonestBlockedRecoveryAt === null || soonest < soonestBlockedRecoveryAt)) {
      soonestBlockedRecoveryAt = soonest
    }
    const primaryReason =
      standings.includes('resting')
        ? 'resting'
        : standings.includes('rate_limited')
          ? 'rate_limited'
          : standings.includes('credential_refused')
            ? 'credential_refused'
            : 'no_key'
    blockedKeepers.push({ keeper: assignment.keeper, reason: primaryReason, soonestRecoveryAt: soonest })
  }

  runnableKeepers.sort((a, b) => a.localeCompare(b))
  blockedKeepers.sort((a, b) => a.keeper.localeCompare(b.keeper))
  unassignedKeepers.sort((a, b) => a.localeCompare(b))

  const totalKeepers = resolved.assignments.length
  let verdict: ReadinessVerdict
  if (runtimes.length === 0 && totalKeepers === 0) {
    verdict = 'empty'
  } else if (totalKeepers > 0) {
    if (runnableKeepers.length === 0) {
      verdict = 'blocked'
    } else if (blockedKeepers.length > 0 || unassignedKeepers.length > 0) {
      verdict = 'degraded'
    } else {
      verdict = 'ready'
    }
  } else {
    verdict = standingCount(allSplit, 'usable') > 0 ? 'ready' : 'blocked'
  }

  return {
    verdict,
    keeperSplit,
    allSplit,
    keeperIds,
    totalKeepers,
    runnableKeepers,
    blockedKeepers,
    unassignedKeepers,
    soonestBlockedRecoveryAt,
  }
}

// ── 공식 클라이언트 / 제공사 풀 식별 (닫힌 합타입, 문자열 휴리스틱 없음) ──

export type OfficialClientFamily =
  | { readonly kind: 'claude_code'; readonly poolId: 'client:claude_code'; readonly title: 'Claude Code' }
  | { readonly kind: 'codex'; readonly poolId: 'client:codex'; readonly title: 'Codex' }
  | { readonly kind: 'acp_antigravity'; readonly poolId: 'client:acp:antigravity'; readonly title: 'Antigravity ACP' }
  | { readonly kind: 'acp_kimi_code'; readonly poolId: 'client:acp:kimi_code'; readonly title: 'Kimi Code ACP' }
  | { readonly kind: 'acp_mistral_vibe'; readonly poolId: 'client:acp:mistral_vibe'; readonly title: 'Mistral Vibe' }
  | { readonly kind: 'other_client'; readonly poolId: string; readonly title: string }

/** Exact wire decoding of `Runtime_quota_window.Source_official_client_home.client`.
 *  `claude_code` / `codex` aliases are kept strictly for legacy fixture compatibility. */
export function parseOfficialClient(rawClient: string): OfficialClientFamily {
  const trimmed = rawClient.trim()
  switch (trimmed) {
    case 'claude-code':
    case 'claude_code':
      return { kind: 'claude_code', poolId: 'client:claude_code', title: 'Claude Code' }
    case 'codex-app-server':
    case 'codex':
      return { kind: 'codex', poolId: 'client:codex', title: 'Codex' }
    case 'acp:antigravity':
      return { kind: 'acp_antigravity', poolId: 'client:acp:antigravity', title: 'Antigravity ACP' }
    case 'acp:kimi_code':
      return { kind: 'acp_kimi_code', poolId: 'client:acp:kimi_code', title: 'Kimi Code ACP' }
    case 'acp:mistral_vibe':
      return { kind: 'acp_mistral_vibe', poolId: 'client:acp:mistral_vibe', title: 'Mistral Vibe' }
    default:
      return trimmed.length > 0
        ? { kind: 'other_client', poolId: `client:${trimmed}`, title: trimmed }
        : { kind: 'other_client', poolId: 'client:unknown', title: '클라이언트 로그인' }
  }
}

interface ProviderPoolIdentity {
  readonly poolId: string
  readonly title: string
  readonly isOfficialClient: boolean
}

function credentialKindLabel(source: ProviderCredentialSource): string {
  switch (source.kind) {
    case 'env':
      return 'API 키'
    case 'file':
      return 'API 키 파일'
    case 'official_client_home':
      return '로그인'
    case 'provider_row':
      return 'runtime.toml 키'
  }
}

function resolveScopePoolIdentity(scope: ProviderUsageScope): ProviderPoolIdentity {
  if (scope.credential_source.kind === 'official_client_home') {
    const family = parseOfficialClient(scope.credential_source.client)
    return { poolId: family.poolId, title: family.title, isOfficialClient: true }
  }
  const primary = scope.providers[0]
  if (primary !== undefined) {
    const trimmedDisplay = primary.display_name.trim()
    const name = trimmedDisplay.length > 0 ? trimmedDisplay : primary.id
    return { poolId: `provider:${name}`, title: name, isOfficialClient: false }
  }
  return {
    poolId: `unconfigured:${scope.scope_id}`,
    title: credentialKindLabel(scope.credential_source),
    isOfficialClient: false,
  }
}

/** Explicit operator-written display name (exact field distinction `display_name !== id`). */
function explicitProviderDisplayName(scope: ProviderUsageScope): string | null {
  const names: string[] = []
  for (const p of scope.providers) {
    const display = p.display_name.trim()
    const id = p.id.trim()
    if (display.length > 0 && display !== id && !names.includes(display)) {
      names.push(display)
    }
  }
  return names.length > 0 ? names.join(' · ') : null
}

function readEmailLabel(
  scope: ProviderUsageScope,
  accountEmails: ReadonlyMap<string, SetupAccountEmail>,
): string | null {
  for (const p of scope.providers) {
    const entry = accountEmails.get(p.id)
    if (entry?.state === 'read') {
      const email = entry.email.trim()
      if (email.length > 0) {
        const parts = [email, ...(entry.plan ?? []).filter((tag) => tag.trim().length > 0)]
        return parts.join(' · ')
      }
    }
  }
  return null
}

export interface CanonicalScopeNaming {
  readonly scopeId: string
  readonly poolId: string
  readonly poolTitle: string
  /** Short identity inside `poolTitle` (e.g. `'계정 #1'`, `'alice@example.com · max'`). */
  readonly memberLabel: string
  /** Account row label inside `ProviderPoolRow.accounts` (e.g. `'계정 #1 · 로그인'`). */
  readonly accountLabel: string
  /** Qualified label inside the flat `silent` list (e.g. `'Claude Code · 계정 #1 · 로그인'`). */
  readonly silentLabel: string
  /** Qualified provider title for `humanRuntimeLabel` (`토큰 · 24시간` & `지금 도는 요청`). */
  readonly providerTitle: string
}

/** Assign one canonical naming record per `scope_id` across all scopes of each pool
 *  (active + silent together) so account ordinals and emails never diverge between
 *  `제공사별 가용 상태`, `한도를 알려 주지 않은 계정`, `토큰 · 24시간`, and `지금 도는 요청`. */
function resolveCanonicalScopeNamings(
  enrichedScopes: readonly EnrichedQuotaScope[],
  accountEmails: ReadonlyMap<string, SetupAccountEmail>,
): ReadonlyMap<string, CanonicalScopeNaming> {
  const byPool = new Map<string, { identity: ProviderPoolIdentity; allItems: EnrichedQuotaScope[] }>()
  for (const item of enrichedScopes) {
    const identity = resolveScopePoolIdentity(item.scope)
    const bucket = byPool.get(identity.poolId)
    if (bucket !== undefined) bucket.allItems.push(item)
    else byPool.set(identity.poolId, { identity, allItems: [item] })
  }

  const byScopeId = new Map<string, CanonicalScopeNaming>()
  for (const [poolId, { identity, allItems }] of byPool.entries()) {
    if (allItems.length === 1) {
      const scope = allItems[0]!.scope
      const kind = credentialKindLabel(scope.credential_source)
      const email = readEmailLabel(scope, accountEmails)
      const explicit = explicitProviderDisplayName(scope)
      const poolTitle = identity.isOfficialClient && explicit !== null ? explicit : identity.title
      if (email !== null) {
        byScopeId.set(scope.scope_id, {
          scopeId: scope.scope_id,
          poolId,
          poolTitle,
          memberLabel: email,
          accountLabel: email,
          silentLabel: `${poolTitle} · ${email}`,
          providerTitle: `${poolTitle} (${email})`,
        })
      } else {
        const hasDistinctExplicit = explicit !== null && explicit !== poolTitle
        const memberLabel = hasDistinctExplicit ? explicit : poolTitle
        const accountLabel = hasDistinctExplicit
          ? `${explicit} · ${kind}`
          : scope.providers.length > 0
            ? `${poolTitle} · ${kind}`
            : kind
        byScopeId.set(scope.scope_id, {
          scopeId: scope.scope_id,
          poolId,
          poolTitle,
          memberLabel,
          accountLabel,
          silentLabel: accountLabel,
          providerTitle: hasDistinctExplicit ? `${poolTitle} (${explicit})` : poolTitle,
        })
      }
      continue
    }

    const poolTitle = identity.title
    let unnamedOrdinal = 0
    const drafts = allItems.map((item) => {
      const scope = item.scope
      const kind = credentialKindLabel(scope.credential_source)
      const email = readEmailLabel(scope, accountEmails)
      if (email !== null) {
        return { scopeId: scope.scope_id, rawMember: email, needsKind: false, kind }
      }
      const explicit = explicitProviderDisplayName(scope)
      if (explicit !== null && explicit !== poolTitle) {
        return { scopeId: scope.scope_id, rawMember: explicit, needsKind: false, kind }
      }
      unnamedOrdinal += 1
      return { scopeId: scope.scope_id, rawMember: `계정 #${unnamedOrdinal}`, needsKind: true, kind }
    })

    // Disambiguate colliding emails or explicit names once across the whole pool.
    const totals = new Map<string, number>()
    for (const draft of drafts) totals.set(draft.rawMember, (totals.get(draft.rawMember) ?? 0) + 1)
    const seen = new Map<string, number>()

    for (const draft of drafts) {
      let memberLabel = draft.rawMember
      if ((totals.get(draft.rawMember) ?? 0) >= 2) {
        const n = (seen.get(draft.rawMember) ?? 0) + 1
        seen.set(draft.rawMember, n)
        memberLabel = `${draft.rawMember} #${n}`
      }
      const accountLabel = draft.needsKind ? `${memberLabel} · ${draft.kind}` : memberLabel
      byScopeId.set(draft.scopeId, {
        scopeId: draft.scopeId,
        poolId,
        poolTitle,
        memberLabel,
        accountLabel,
        silentLabel: `${poolTitle} · ${accountLabel}`,
        providerTitle: `${poolTitle} (${memberLabel})`,
      })
    }
  }
  return byScopeId
}

export function humanRuntimeLabel(
  runtimeId: string,
  runtimeById: ReadonlyMap<string, RuntimeResolution>,
  providerTitleById: ReadonlyMap<string, string>,
  runtimeProviderTitleById?: ReadonlyMap<string, string>,
): string {
  const rt = runtimeById.get(runtimeId)
  if (rt === undefined) return runtimeId
  const scopedTitle = runtimeProviderTitleById?.get(runtimeId) ?? providerTitleById.get(rt.provider_id)
  const provider =
    scopedTitle !== undefined
      ? scopedTitle
      : rt.provider.trim().length > 0 && rt.provider.trim() !== rt.provider_id.trim()
        ? rt.provider.trim()
        : rt.provider_id
  return rt.model.trim().length > 0 ? `${provider} · ${rt.model.trim()}` : provider
}

/** Avoid showing `'0%'` for a usable non-zero fraction (`0 < pct < 0.5`). */
export function formatRemainingPct(pct: number): string {
  if (pct > 0 && pct < 0.5) return '<1%'
  return `${Math.round(pct)}%`
}

// ── 남은 한도 (제공사 풀 + 개별 계정 단위) ──

/** A window's length in words: 5시간, 7일, 90분, or the provider's label. */
export function windowLengthLabel(kind: ProviderUsageWindowKind): string {
  switch (kind.kind) {
    case 'five_hour':
      return '5시간'
    case 'seven_day':
      return '7일'
    case 'duration_minutes': {
      const minutes = kind.minutes
      if (minutes > 0 && minutes % 1440 === 0) return `${minutes / 1440}일`
      if (minutes > 0 && minutes % 60 === 0) return `${minutes / 60}시간`
      return `${minutes}분`
    }
    case 'provider_label':
      return kind.label
  }
}

/** A window by its length. Its limit id joins the length only to tell it
 *  apart from another window of the same account and the same length. */
function windowLabel(window: ProviderUsageWindow, accountWindows: readonly ProviderUsageWindow[]): string {
  const length = windowLengthLabel(window.window)
  const sameLength = accountWindows.filter((other) => windowLengthLabel(other.window) === length).length
  return window.limit_id === null || sameLength < 2 ? length : `${length} (${window.limit_id})`
}

export type AccountWindowChip =
  | {
      readonly kind: 'gating_pct'
      readonly label: string
      readonly isProviderLabel: boolean
      readonly remainingPct: number
      readonly spent: boolean
      readonly resetsAt: number | null
      readonly durationSec: number | null
      readonly isBottleneck: boolean
    }
  | {
      readonly kind: 'reset_elapsed'
      readonly label: string
      readonly text: string
    }
  | {
      readonly kind: 'credit_or_note'
      readonly label: string
      readonly text: string
      readonly isCredit: boolean
    }

export type AccountEffectiveStatus = 'usable' | 'credit' | 'reset_ready' | 'note_only' | 'unusable'

export interface AccountQuotaRow {
  readonly scopeId: string
  readonly poolId: string
  readonly label: string
  readonly memberLabel: string
  readonly providerTitle: string
  readonly credentialKind: string
  readonly isUsable: boolean
  readonly status: AccountEffectiveStatus
  readonly statusLabel: string
  /** Effective remaining share: `0` when `!isUsable` with a `%` gating window,
   *  `null` for credit/note/reset-ready/0-window rows so non-percentage rows never draw a `0%` bar. */
  readonly effectiveRemainingPct: number | null
  readonly bottleneckLabel: string | null
  readonly bottleneckResetAt: number | null
  readonly soonestRecoveryAt: number | null
  readonly windows: readonly AccountWindowChip[]
  readonly summaryText: string
  readonly keeperCount: number
  readonly enriched: EnrichedQuotaScope
}

export type ProviderPoolStatus = 'usable' | 'partial' | 'exhausted'

export interface ProviderPoolRow {
  readonly poolId: string
  readonly title: string
  readonly status: ProviderPoolStatus
  readonly statusLabel: string
  readonly usableCount: number
  readonly totalCount: number
  readonly accounts: readonly AccountQuotaRow[]
  /** For single-account pools: its bottleneck %. For multi-account: share of usable accounts (%). */
  readonly effectivePct: number | null
  readonly primarySummary: string
  readonly timingLabel: string
  readonly timingResetAt: number | null
  readonly keeperCount: number
}

export interface SilentAccountRow {
  readonly scopeId: string
  readonly label: string
  readonly memberLabel: string
  readonly providerTitle: string
}

export interface ProviderPoolQuotaView {
  readonly pools: readonly ProviderPoolRow[]
  readonly usablePoolCount: number
  readonly totalPoolCount: number
  readonly silent: readonly SilentAccountRow[]
  readonly silentScopes: readonly EnrichedQuotaScope[]
  readonly providerTitleById: ReadonlyMap<string, string>
  readonly runtimeProviderTitleById: ReadonlyMap<string, string>
}

function pctLabel(pct: number): string {
  return `${Math.round(pct)}%`
}

function roleNoteSuffix(role: ProviderUsageWindow['role']): string {
  switch (role) {
    case 'gates_model_calls':
      return ''
    case 'counts_other_use':
      return ' (비차단)'
    case 'unclassified_limit':
      return ' (차단 여부 미확인)'
  }
}

function noteChip(
  window: ProviderUsageWindow,
  label: string,
  nowUnix: number,
): AccountWindowChip {
  const u = window.utilization
  switch (u.unit) {
    case 'fraction':
    case 'percent':
      if (isWindowResetElapsed(window, nowUnix)) {
        return { kind: 'reset_elapsed', label, text: '리셋 경과 · 대기' }
      }
      return {
        kind: 'credit_or_note',
        label,
        text: `${pctLabel(utilizationToPct(u) ?? 0)} 사용${roleNoteSuffix(window.role)}`,
        isCredit: false,
      }
    case 'usd':
      return {
        kind: 'credit_or_note',
        label,
        text: u.limit !== null ? `${formatUsd(u.value)} / ${formatUsd(u.limit)} 사용` : `${formatUsd(u.value)} 사용`,
        isCredit: true,
      }
    case 'credit_balance':
      return {
        kind: 'credit_or_note',
        label,
        text: `잔액 ${formatCreditBalance(u.remaining, u.total, u.currency)}`,
        isCredit: true,
      }
    case 'credit_unlimited':
      return { kind: 'credit_or_note', label, text: '무제한 크레딧', isCredit: true }
    case 'credit_overage':
      return {
        kind: 'credit_or_note',
        label,
        text: u.in_use ? '추가 크레딧 사용 중' : '추가 크레딧 활성',
        isCredit: true,
      }
    case 'credit_retracted':
      return { kind: 'credit_or_note', label, text: '잔액 보고 철회', isCredit: false }
  }
}

/** Conjunctive recovery time for an unusable account:
 *  - Auth/config/payment refusals never auto-recover on a timer (`null`).
 *  - Across multiple spent gating windows on the same account, ALL must reset (`Math.max`).
 *  - Across distinct runtimes sharing the account, the earliest runtime lifting unblocks (`Math.min`). */
function accountRecoveryAt(
  item: EnrichedQuotaScope,
  gatingChips: readonly Extract<AccountWindowChip, { kind: 'gating_pct' }>[],
  nowUnix: number,
): number | null {
  if (item.usability.kind === 'unusable' && item.usability.reason !== 'exhausted_resting') {
    return null
  }

  let runtimeEarliest: number | null = null
  for (const rt of item.scopeRuntimes) {
    const rec = runtimeRecoveryAt(rt, nowUnix)
    if (rec !== null && (runtimeEarliest === null || rec < runtimeEarliest)) {
      runtimeEarliest = rec
    }
  }

  let spentLatest: number | null = null
  for (const chip of gatingChips) {
    if (!chip.spent) continue
    if (chip.resetsAt !== null && Number.isFinite(chip.resetsAt) && chip.resetsAt > nowUnix) {
      spentLatest = spentLatest === null ? chip.resetsAt : Math.max(spentLatest, chip.resetsAt)
    }
  }

  if (runtimeEarliest !== null && spentLatest !== null) {
    return Math.max(runtimeEarliest, spentLatest)
  }
  return spentLatest ?? runtimeEarliest
}

function buildAccountRow(
  item: EnrichedQuotaScope,
  naming: CanonicalScopeNaming,
  nowUnix: number,
): AccountQuotaRow {
  const { scope } = item
  const rawChips: AccountWindowChip[] = scope.windows.map((window) => {
    const chipLabel = windowLabel(window, scope.windows)
    const u = window.utilization
    if (
      window.role === 'gates_model_calls'
      && (u.unit === 'fraction' || u.unit === 'percent')
      && !isWindowResetElapsed(window, nowUnix)
    ) {
      const used = utilizationToPct(u)
      if (used !== null) {
        const remainingPct = Math.max(0, Math.min(100, 100 - used))
        return {
          kind: 'gating_pct',
          label: chipLabel,
          isProviderLabel: window.window.kind === 'provider_label',
          remainingPct,
          spent: remainingPct <= 0,
          resetsAt: window.resets_at,
          durationSec: windowDurationSec(window.window),
          isBottleneck: false,
        }
      }
    }
    return noteChip(window, chipLabel, nowUnix)
  })

  const gatingChips = rawChips.filter(
    (chip): chip is Extract<AccountWindowChip, { kind: 'gating_pct' }> => chip.kind === 'gating_pct',
  )
  // Trust authoritative `item.isUsable` from `computeScopeUsability` + `classifyQuotaScope`
  // so hybrid credits, overage, unlimited credits, and per-model sources (`antigravity.usage`)
  // stay aligned with the backend and account detail drawer.
  const isUsable = item.isUsable

  const bottleneckCandidates = isUsable
    ? gatingChips.filter((chip) => !chip.spent)
    : gatingChips

  let bottleneckChip: Extract<AccountWindowChip, { kind: 'gating_pct' }> | null = null
  for (const chip of bottleneckCandidates) {
    if (bottleneckChip === null) {
      bottleneckChip = chip
      continue
    }
    if (chip.remainingPct < bottleneckChip.remainingPct) {
      bottleneckChip = chip
    } else if (chip.remainingPct === bottleneckChip.remainingPct) {
      const aDur = chip.durationSec ?? 0
      const bDur = bottleneckChip.durationSec ?? 0
      if (chip.spent && aDur !== bDur) {
        if (aDur > bDur) bottleneckChip = chip
      } else {
        const aReset = chip.resetsAt ?? Number.POSITIVE_INFINITY
        const bReset = bottleneckChip.resetsAt ?? Number.POSITIVE_INFINITY
        if (aReset < bReset) bottleneckChip = chip
      }
    }
  }

  const windows: readonly AccountWindowChip[] = rawChips
    .map((chip) => (chip === bottleneckChip ? { ...chip, isBottleneck: true } : chip))
    .sort((a, b) => {
      if (a.kind === 'gating_pct' && b.kind === 'gating_pct') {
        if (a.isBottleneck !== b.isBottleneck) return a.isBottleneck ? -1 : 1
        return a.remainingPct - b.remainingPct
      }
      if (a.kind === 'gating_pct') return -1
      if (b.kind === 'gating_pct') return 1
      if (a.kind === 'credit_or_note' && b.kind === 'credit_or_note') {
        return Number(b.isCredit) - Number(a.isCredit)
      }
      if (a.kind === 'credit_or_note') return -1
      if (b.kind === 'credit_or_note') return 1
      return 0
    })

  const creditChips = windows.filter(
    (chip): chip is Extract<AccountWindowChip, { kind: 'credit_or_note' }> =>
      chip.kind === 'credit_or_note' && chip.isCredit,
  )
  const hasResetElapsed = windows.some((chip) => chip.kind === 'reset_elapsed')
  const soonestRecoveryAt = isUsable ? null : accountRecoveryAt(item, gatingChips, nowUnix)

  let status: AccountEffectiveStatus
  let statusLabel: string
  let effectiveRemainingPct: number | null
  let summaryText: string

  if (!isUsable) {
    status = 'unusable'
    effectiveRemainingPct = bottleneckChip !== null ? 0 : null
    if (item.usability.kind === 'unusable' && item.usability.reason !== 'exhausted_resting') {
      statusLabel = unusableReasonLabel(item.usability.reason)
      summaryText = creditChips.length > 0
        ? `${statusLabel} · ${creditChips.map((chip) => chip.text).join(' · ')}`
        : statusLabel
    } else if (bottleneckChip !== null && bottleneckChip.spent) {
      statusLabel = bottleneckChip.isProviderLabel ? '한도 소진' : `${bottleneckChip.label} 소진`
      summaryText = `${bottleneckChip.label} 0% 남음`
    } else if (bottleneckChip === null && creditChips.length > 0) {
      statusLabel = '잔액 소진'
      summaryText = creditChips.map((chip) => chip.text).join(' · ')
    } else {
      statusLabel = '휴식 중'
      summaryText = '일시 중지 · 휴식 중'
    }
  } else if (bottleneckChip !== null) {
    status = 'usable'
    statusLabel = '가용'
    effectiveRemainingPct = bottleneckChip.remainingPct
    summaryText = `${bottleneckChip.label} ${formatRemainingPct(bottleneckChip.remainingPct)} 남음`
  } else if (creditChips.length > 0) {
    status = 'credit'
    statusLabel = item.usability.kind === 'usable_overage' ? '추가 크레딧' : '크레딧'
    effectiveRemainingPct = null
    summaryText = creditChips.map((chip) => chip.text).join(' · ')
  } else if (hasResetElapsed) {
    status = 'reset_ready'
    statusLabel = '리셋 대기'
    effectiveRemainingPct = null
    summaryText = '리셋 경과 · 다음 호출 대기'
  } else {
    status = 'note_only'
    statusLabel = '가용'
    effectiveRemainingPct = null
    summaryText = windows
      .map((chip) => (chip.kind === 'credit_or_note' || chip.kind === 'reset_elapsed' ? chip.text : ''))
      .filter((t) => t.length > 0)
      .join(' · ') || '가용'
  }

  return {
    scopeId: scope.scope_id,
    poolId: naming.poolId,
    label: naming.accountLabel,
    memberLabel: naming.memberLabel,
    providerTitle: naming.providerTitle,
    credentialKind: credentialKindLabel(scope.credential_source),
    isUsable,
    status,
    statusLabel,
    effectiveRemainingPct,
    bottleneckLabel: bottleneckChip?.label ?? null,
    bottleneckResetAt: bottleneckChip?.resetsAt ?? null,
    soonestRecoveryAt,
    windows,
    summaryText,
    keeperCount: item.impact.keepers.length,
    enriched: item,
  }
}

function compareAccountRows(a: AccountQuotaRow, b: AccountQuotaRow): number {
  if (a.isUsable !== b.isUsable) return a.isUsable ? -1 : 1
  if (a.isUsable) {
    const aPct = a.effectiveRemainingPct ?? UNMETERED_SORT_SENTINEL
    const bPct = b.effectiveRemainingPct ?? UNMETERED_SORT_SENTINEL
    return aPct - bPct || a.label.localeCompare(b.label)
  }
  const aRec = a.soonestRecoveryAt ?? Number.POSITIVE_INFINITY
  const bRec = b.soonestRecoveryAt ?? Number.POSITIVE_INFINITY
  return aRec - bRec || a.label.localeCompare(b.label)
}

function formatCountdownShort(ts: number | null, nowUnix: number): string {
  if (ts === null || !Number.isFinite(ts)) return '시각 미정'
  return formatReleaseSummary(ts, true, nowUnix).countdown
}

function buildMultiAccountSummary(accounts: readonly AccountQuotaRow[]): string {
  const usableGating = accounts
    .filter((acc) => acc.isUsable && acc.effectiveRemainingPct !== null)
    .map((acc) => acc.effectiveRemainingPct!)
    .sort((a, b) => a - b)
  const usableCredits = accounts
    .filter((acc) => acc.isUsable && acc.status === 'credit')
    .map((acc) => acc.summaryText)
  const resetReadyCount = accounts.filter((acc) => acc.status === 'reset_ready').length
  const parts: string[] = []
  if (usableGating.length === 1) {
    parts.push(`가용 잔여 ${formatRemainingPct(usableGating[0]!)}`)
  } else if (usableGating.length > 1) {
    const min = formatRemainingPct(usableGating[0]!)
    const max = formatRemainingPct(usableGating[usableGating.length - 1]!)
    parts.push(min === max ? `가용 잔여 ${min}` : `가용 잔여 ${min}–${max}`)
  }
  if (usableCredits.length > 0) {
    parts.push(usableCredits.slice(0, 2).join(' · '))
  }
  if (resetReadyCount > 0) {
    parts.push(`리셋 완료 ${resetReadyCount}`)
  }
  if (parts.length > 0) return parts.join(' · ')
  const firstUnusable = accounts.find((acc) => !acc.isUsable)
  return firstUnusable !== undefined ? firstUnusable.summaryText : '가용'
}

export function buildProviderPoolView(
  enrichedScopes: readonly EnrichedQuotaScope[],
  accountEmails: ReadonlyMap<string, SetupAccountEmail>,
  nowUnix: number,
): ProviderPoolQuotaView {
  const scopeNamingById = resolveCanonicalScopeNamings(enrichedScopes, accountEmails)
  const providerTitleById = new Map<string, string>()
  const runtimeProviderTitleById = new Map<string, string>()
  const grouped = new Map<string, { title: string; items: EnrichedQuotaScope[] }>()
  const silentItems: EnrichedQuotaScope[] = []

  for (const item of enrichedScopes) {
    const naming = scopeNamingById.get(item.scope.scope_id)!
    for (const p of item.scope.providers) {
      if (!providerTitleById.has(p.id)) providerTitleById.set(p.id, naming.providerTitle)
    }
    for (const rtId of item.scope.runtime_ids) {
      if (!runtimeProviderTitleById.has(rtId)) runtimeProviderTitleById.set(rtId, naming.providerTitle)
    }
    if (item.scope.windows.length === 0 && item.isUsable) {
      silentItems.push(item)
      continue
    }
    const bucket = grouped.get(naming.poolId)
    if (bucket !== undefined) {
      bucket.items.push(item)
    } else {
      grouped.set(naming.poolId, { title: naming.poolTitle, items: [item] })
    }
  }

  const pools: ProviderPoolRow[] = []
  for (const [poolId, { title, items }] of grouped.entries()) {
    const accounts = items
      .map((item) => buildAccountRow(item, scopeNamingById.get(item.scope.scope_id)!, nowUnix))
      .sort(compareAccountRows)

    const usableCount = accounts.filter((acc) => acc.isUsable).length
    const totalCount = accounts.length
    const status: ProviderPoolStatus =
      usableCount === 0 ? 'exhausted' : usableCount < totalCount ? 'partial' : 'usable'

    const keeperSet = new Set<string>()
    for (const acc of accounts) {
      for (const k of acc.enriched.impact.keepers) keeperSet.add(k)
    }

    let soonestRecovery: number | null = null
    let soonestActiveReset: number | null = null
    for (const acc of accounts) {
      if (!acc.isUsable && acc.soonestRecoveryAt !== null && acc.soonestRecoveryAt > nowUnix) {
        soonestRecovery = soonestRecovery === null
          ? acc.soonestRecoveryAt
          : Math.min(soonestRecovery, acc.soonestRecoveryAt)
      }
      if (acc.isUsable && acc.bottleneckResetAt !== null && acc.bottleneckResetAt > nowUnix) {
        soonestActiveReset = soonestActiveReset === null
          ? acc.bottleneckResetAt
          : Math.min(soonestActiveReset, acc.bottleneckResetAt)
      }
    }

    const isSingle = totalCount === 1
    const sole = isSingle ? accounts[0]! : null
    const allAuthOrConfigBlocked =
      status === 'exhausted'
      && accounts.every(
        (acc) => acc.enriched.usability.kind === 'unusable' && acc.enriched.usability.reason !== 'exhausted_resting',
      )

    const statusLabel = isSingle
      ? sole!.statusLabel
      : status === 'exhausted'
        ? allAuthOrConfigBlocked
          ? `0 / ${totalCount} 차단`
          : `0 / ${totalCount} 소진`
        : `${usableCount} / ${totalCount} 가용`

    const effectivePct = isSingle
      ? sole!.effectiveRemainingPct
      : (usableCount / totalCount) * 100

    const primarySummary = isSingle
      ? sole!.summaryText
      : buildMultiAccountSummary(accounts)

    let timingLabel = ''
    let timingResetAt: number | null = null
    if (status === 'exhausted') {
      timingResetAt = soonestRecovery
      timingLabel = soonestRecovery !== null ? `복구 ${formatCountdownShort(soonestRecovery, nowUnix)}` : ''
    } else if (status === 'partial') {
      timingResetAt = soonestRecovery
      timingLabel = soonestRecovery !== null ? `다음 충원 ${formatCountdownShort(soonestRecovery, nowUnix)}` : ''
    } else if (soonestActiveReset !== null) {
      timingResetAt = soonestActiveReset
      timingLabel = `리셋 ${formatCountdownShort(soonestActiveReset, nowUnix)}`
    }

    pools.push({
      poolId,
      title,
      status,
      statusLabel,
      usableCount,
      totalCount,
      accounts,
      effectivePct,
      primarySummary,
      timingLabel,
      timingResetAt,
      keeperCount: keeperSet.size,
    })
  }

  // Actionable ordering: usable & partial pools FIRST (what can take work now,
  // lowest headroom first), then exhausted pools sorted by soonest recovery.
  pools.sort((a, b) => {
    const aAvail = a.status === 'exhausted' ? 1 : 0
    const bAvail = b.status === 'exhausted' ? 1 : 0
    if (aAvail !== bAvail) return aAvail - bAvail
    if (aAvail === 0) {
      const aMetered = a.effectivePct !== null ? 0 : 1
      const bMetered = b.effectivePct !== null ? 0 : 1
      if (aMetered !== bMetered) return aMetered - bMetered
      if (a.effectivePct !== null && b.effectivePct !== null && a.effectivePct !== b.effectivePct) {
        return a.effectivePct - b.effectivePct
      }
      return b.keeperCount - a.keeperCount || a.title.localeCompare(b.title)
    }
    const aRec = a.timingResetAt ?? Number.POSITIVE_INFINITY
    const bRec = b.timingResetAt ?? Number.POSITIVE_INFINITY
    return aRec - bRec || a.title.localeCompare(b.title)
  })

  const silent: SilentAccountRow[] = silentItems.map((item) => {
    const naming = scopeNamingById.get(item.scope.scope_id)!
    return {
      scopeId: item.scope.scope_id,
      label: naming.silentLabel,
      memberLabel: naming.memberLabel,
      providerTitle: naming.providerTitle,
    }
  })

  return {
    pools,
    usablePoolCount: pools.filter((pool) => pool.status !== 'exhausted').length,
    totalPoolCount: pools.length,
    silent,
    silentScopes: silentItems,
    providerTitleById,
    runtimeProviderTitleById,
  }
}

// ── 지금 도는 요청 ──

export type PoolRow =
  | {
      readonly kind: 'read'
      readonly pool: string
      readonly runtimeIds: readonly string[]
      readonly active: number
      readonly max: number
      readonly queue: number
    }
  /** No scheduler answered for the pool: its counts are unknown, not zero. */
  | { readonly kind: 'unread'; readonly pool: string; readonly runtimeIds: readonly string[] }

export interface PoolView {
  /** Pools with a queue first, then the fullest. Unread pools last. */
  readonly rows: readonly PoolRow[]
  /** The rows to show at once, in the same order: pools running or queueing
   *  a request, and pools no scheduler answered for. */
  readonly busy: readonly PoolRow[]
  /** Pools with nothing running and nothing waiting, in the same order. */
  readonly idle: readonly PoolRow[]
  readonly active: number
  readonly max: number
  readonly queue: number
  readonly unread: number
}

/** What a pool row is doing, which its border and motion show:
 *  - running: a request runs in it now (a queue may wait behind it);
 *  - queued: nothing runs, and a request waits;
 *  - idle: nothing runs and nothing waits;
 *  - unread: no scheduler answered, so its counts are unknown. */
export type PoolState = 'running' | 'queued' | 'idle' | 'unread'

export function poolState(row: PoolRow): PoolState {
  switch (row.kind) {
    case 'read':
      if (row.active > 0) return 'running'
      return row.queue > 0 ? 'queued' : 'idle'
    case 'unread':
      return 'unread'
  }
}

/** A pool that runs nothing and has nothing waiting. A pool no scheduler
 *  answered for is not idle: its counts are unknown. */
function isIdle(row: PoolRow): boolean {
  return poolState(row) === 'idle'
}

function poolOrder(a: PoolRow, b: PoolRow): number {
  if (a.kind === 'read' && b.kind === 'read') {
    return b.queue - a.queue || b.active / Math.max(b.max, 1) - a.active / Math.max(a.max, 1)
  }
  if (a.kind === 'read') return -1
  if (b.kind === 'read') return 1
  return 0
}

export function poolView(pools: readonly ProviderAdmissionPool[]): PoolView {
  const rows: PoolRow[] = pools.map((pool) =>
    pool.snapshot === null
      ? { kind: 'unread', pool: pool.pool, runtimeIds: pool.runtime_ids }
      : {
          kind: 'read',
          pool: pool.pool,
          runtimeIds: pool.runtime_ids,
          active: pool.snapshot.active,
          max: pool.snapshot.max_slots,
          queue: pool.snapshot.queue_length,
        })
  // Array.prototype.sort is stable, so equal pools keep the server's order.
  rows.sort(poolOrder)
  let active = 0
  let max = 0
  let queue = 0
  let unread = 0
  for (const row of rows) {
    switch (row.kind) {
      case 'read':
        active += row.active
        max += row.max
        queue += row.queue
        break
      case 'unread':
        unread += 1
        break
    }
  }
  return {
    rows,
    busy: rows.filter((row) => !isIdle(row)),
    idle: rows.filter(isIdle),
    active,
    max,
    queue,
    unread,
  }
}
