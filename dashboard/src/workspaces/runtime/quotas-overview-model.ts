/**
 * Pure projections for Runtime · Quotas overview:
 * - Provider-pool grouped quota availability (`buildProviderPoolView`), trusting
 *   `EnrichedQuotaScope.isUsable` (from the server's account standing),
 *   keeping each account's windows together, and collapsing multi-account official
 *   client logins without raw connection-hash spam.
 *
 * The clock is passed explicitly (`nowUnix`), so every function here is pure.
 */

import { formatReleaseSummary } from './quota-rest-groups'
import {
  utilizationToPct,
  windowDurationSec,
  type EnrichedQuotaScope,
} from './quota-scope-view'
import { NO_RUNTIME_LABEL, standingShortLabel } from './standing-view'
import {
  formatCreditBalance,
  formatUsd,
  isWindowResetElapsed,
  modelGroupLimits,
  windowResetForDisplay,
  RESET_WITHOUT_OBSERVATION,
  type ProviderCredentialSource,
  type ProviderUsageScope,
  type ProviderUsageWindow,
  type ProviderUsageWindowKind,
  type RuntimeResolution,
  type SetupAccountEmail,
} from './types'

const UNMETERED_SORT_SENTINEL = 101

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

const PLAN_PROVIDER_PREFIXES: Readonly<Record<string, string>> = {
  claude_max: 'max',
  claude_team: 'team',
  claude_pro: 'pro',
  claude_enterprise: 'enterprise',
  chatgpt_plus: 'plus',
  chatgpt_pro: 'pro',
  chatgpt_team: 'team',
}

function normalizePlanTag(tag: string): string {
  return PLAN_PROVIDER_PREFIXES[tag] ?? tag
}

function formatPlanSummary(
  planTags: readonly string[],
  disambiguationOrdinal: number | null,
): string | null {
  if (planTags.length === 0) return null
  const normalized = planTags.map(normalizePlanTag)
  if (disambiguationOrdinal !== null) {
    const last = normalized.length - 1
    normalized[last] = `${normalized[last]} #${disambiguationOrdinal}`
  }
  return normalized.join(' · ')
}

interface ReadAccountIdentity {
  readonly email: string
  readonly planTags: readonly string[]
}

function readAccountIdentity(
  scope: ProviderUsageScope,
  accountEmails: ReadonlyMap<string, SetupAccountEmail>,
): ReadAccountIdentity | null {
  for (const p of scope.providers) {
    const entry = accountEmails.get(p.id)
    if (entry?.state === 'read') {
      const email = entry.email.trim()
      if (email.length > 0) {
        const planTags = (entry.plan ?? []).map((tag) => tag.trim()).filter((tag) => tag.length > 0)
        return { email, planTags }
      }
    }
  }
  return null
}

function formatAccountIdentityText(identity: ReadAccountIdentity): string {
  return [identity.email, ...identity.planTags].join(' · ')
}

export interface CanonicalScopeNaming {
  readonly scopeId: string
  readonly poolId: string
  readonly poolTitle: string
  /** Primary identity rendered ahead of `planSummary` (e.g. `'alice@example.com'`, `'계정 #1 · 로그인'`). */
  readonly primaryLabel: string
  /** Normalized plan tags rendered alongside `primaryLabel`, or null when the account has no plan tags. */
  readonly planSummary: string | null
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
      const accountIdentity = readAccountIdentity(scope, accountEmails)
      const explicit = explicitProviderDisplayName(scope)
      const poolTitle = identity.isOfficialClient && explicit !== null ? explicit : identity.title
      if (accountIdentity !== null) {
        const emailText = formatAccountIdentityText(accountIdentity)
        const planSummary = formatPlanSummary(accountIdentity.planTags, null)
        byScopeId.set(scope.scope_id, {
          scopeId: scope.scope_id,
          poolId,
          poolTitle,
          primaryLabel: accountIdentity.email,
          planSummary,
          memberLabel: emailText,
          accountLabel: emailText,
          silentLabel: `${poolTitle} · ${emailText}`,
          providerTitle: `${poolTitle} (${emailText})`,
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
          primaryLabel: accountLabel,
          planSummary: null,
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
      const accountIdentity = readAccountIdentity(scope, accountEmails)
      if (accountIdentity !== null) {
        return {
          scopeId: scope.scope_id,
          rawMember: formatAccountIdentityText(accountIdentity),
          accountIdentity,
          needsKind: false,
          kind,
        }
      }
      const explicit = explicitProviderDisplayName(scope)
      if (explicit !== null && explicit !== poolTitle) {
        return { scopeId: scope.scope_id, rawMember: explicit, accountIdentity: null, needsKind: false, kind }
      }
      unnamedOrdinal += 1
      return {
        scopeId: scope.scope_id,
        rawMember: `계정 #${unnamedOrdinal}`,
        accountIdentity: null,
        needsKind: true,
        kind,
      }
    })

    // Disambiguate colliding emails or explicit names once across the whole pool.
    const totals = new Map<string, number>()
    for (const draft of drafts) totals.set(draft.rawMember, (totals.get(draft.rawMember) ?? 0) + 1)
    const seen = new Map<string, number>()

    for (const draft of drafts) {
      let ordinal: number | null = null
      let memberLabel = draft.rawMember
      if ((totals.get(draft.rawMember) ?? 0) >= 2) {
        ordinal = (seen.get(draft.rawMember) ?? 0) + 1
        seen.set(draft.rawMember, ordinal)
        memberLabel = `${draft.rawMember} #${ordinal}`
      }
      const accountLabel = draft.needsKind ? `${memberLabel} · ${draft.kind}` : memberLabel
      const hasPlanTags = draft.accountIdentity !== null && draft.accountIdentity.planTags.length > 0
      const primaryLabel = hasPlanTags ? draft.accountIdentity!.email : accountLabel
      const planSummary = hasPlanTags
        ? formatPlanSummary(draft.accountIdentity!.planTags, ordinal)
        : null
      byScopeId.set(draft.scopeId, {
        scopeId: draft.scopeId,
        poolId,
        poolTitle,
        primaryLabel,
        planSummary,
        memberLabel,
        accountLabel,
        silentLabel: `${poolTitle} · ${accountLabel}`,
        providerTitle: `${poolTitle} (${memberLabel})`,
      })
    }
  }
  return byScopeId
}

/** Each account as `<provider (account)>`, by scope id, named as the limits
 *  tab names it. */
export function accountTitlesByScopeId(
  enrichedScopes: readonly EnrichedQuotaScope[],
  accountEmails: ReadonlyMap<string, SetupAccountEmail>,
): ReadonlyMap<string, string> {
  const namings = resolveCanonicalScopeNamings(enrichedScopes, accountEmails)
  return new Map([...namings].map(([scopeId, naming]) => [scopeId, naming.providerTitle]))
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

/** Reserve the endpoints for exact exhaustion and a completely unused limit. */
export function formatRemainingPct(pct: number): string {
  if (pct > 0 && pct < 1) return '<1%'
  if (pct > 99 && pct < 100) return '>99%'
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

const RAW_WINDOW_LABELS: Readonly<Record<string, string>> = {
  seven_day_overage_included: '7일 추가 한도',
  five_hour_overage_included: '5시간 추가 한도',
  monthly: '월간',
  weekly: '주간',
  daily: '일간',
  'free model requests, daily': '무료 모델 일간 요청',
  '1 x unit 5': '단위 한도 (1×5)',
}

function windowDisplayBaseLabel(kind: ProviderUsageWindowKind): string {
  if (kind.kind === 'provider_label') {
    return RAW_WINDOW_LABELS[kind.label] ?? kind.label
  }
  return windowLengthLabel(kind)
}

/** A window by its raw canonical label and human display label. Its limit id joins
 *  each label only to tell it apart from another window of the same account and length. */
function windowLabels(
  window: ProviderUsageWindow,
  accountWindows: readonly ProviderUsageWindow[],
): { readonly label: string; readonly displayLabel: string } {
  const length = windowLengthLabel(window.window)
  const displayBase = windowDisplayBaseLabel(window.window)
  const sameLength = accountWindows.filter((other) => windowLengthLabel(other.window) === length).length
  if (window.limit_id === null || sameLength < 2) {
    return { label: length, displayLabel: displayBase }
  }
  return {
    label: `${length} (${window.limit_id})`,
    displayLabel: `${displayBase} (${window.limit_id})`,
  }
}

export type AccountWindowChip =
  | {
      readonly kind: 'gating_pct'
      readonly label: string
      readonly displayLabel: string
      /** When the provider last reported this window (unix seconds). */
      readonly observedAt: number
      readonly isProviderLabel: boolean
      readonly remainingPct: number
      readonly spent: boolean
      /** This limit has room but a sibling blocks its model group. */
      readonly blockedByGroup: boolean
      readonly resetsAt: number | null
      readonly durationSec: number | null
      readonly isBottleneck: boolean
    }
  | {
      readonly kind: 'reset_elapsed'
      readonly label: string
      readonly displayLabel: string
      readonly text: string
      readonly observedAt: number
      /** The window gates model calls (`role = gates_model_calls`). */
      readonly gatesCalls: boolean
      /** The window was drawn as a meter before its reset passed. */
      readonly metered: boolean
    }
  | {
      readonly kind: 'credit_or_note'
      readonly label: string
      readonly displayLabel: string
      readonly text: string
      readonly isCredit: boolean
      /** A balance with nothing left: it says why calls cannot spend it,
       *  not what they can. */
      readonly exhausted: boolean
      readonly observedAt: number
      /** Room left in a window the provider meters without saying whether
       *  spending it blocks calls (`role = unclassified_limit`). It is drawn,
       *  and takes no part in the row's gauge, bottleneck or status. */
      readonly meter?: { readonly remainingPct: number; readonly resetsAt: number | null }
    }

/** When the value a row's summary or gauge reads was observed. A window
 *  whose reset passed gives its last observation, before the reset. */
export interface RowObservation {
  readonly at: number
  readonly lastBeforeReset: boolean
}

export type AccountEffectiveStatus = 'usable' | 'credit' | 'reset_ready' | 'note_only' | 'unusable'

export interface AccountQuotaRow {
  readonly scopeId: string
  readonly poolId: string
  readonly label: string
  readonly primaryLabel: string
  readonly planSummary: string | null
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
  readonly bottleneckDisplayLabel: string | null
  readonly bottleneckResetAt: number | null
  readonly soonestRecoveryAt: number | null
  readonly windows: readonly AccountWindowChip[]
  readonly summaryText: string
  /** When the oldest window the summary or the gauge reads was observed;
   *  null when they read no window (a standing). */
  readonly summaryObserved: RowObservation | null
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
    case 'display_only_credit':
      return ' (비차단)'
    case 'unclassified_limit':
      return ' (차단 여부 미확인)'
  }
}

/** A share window whose blocking is unknown is drawn as a meter under its own
 *  name, below the row. */
function isMeteredWindow(window: ProviderUsageWindow): boolean {
  const unit = window.utilization.unit
  return window.role === 'unclassified_limit' && (unit === 'fraction' || unit === 'percent')
}

/** Whether a chip belongs to such a window, so the row draws it in its strip
 *  and does not repeat its text without the name. */
export function isMeteredChip(chip: AccountWindowChip): boolean {
  return (chip.kind === 'credit_or_note' && chip.meter !== undefined)
    || (chip.kind === 'reset_elapsed' && chip.metered)
}

function oldestObservation(chips: readonly AccountWindowChip[]): RowObservation | null {
  if (chips.length === 0) return null
  return {
    at: Math.min(...chips.map((chip) => chip.observedAt)),
    lastBeforeReset: chips.every((chip) => chip.kind === 'reset_elapsed'),
  }
}

function noteChip(
  window: ProviderUsageWindow,
  label: string,
  displayLabel: string,
  nowUnix: number,
): AccountWindowChip {
  const observedAt = window.observed_at
  // A value read before the window reset says nothing of the new window,
  // whatever its unit.
  if (isWindowResetElapsed(window, nowUnix)) {
    return {
      kind: 'reset_elapsed',
      label,
      displayLabel,
      text: RESET_WITHOUT_OBSERVATION,
      observedAt,
      gatesCalls: window.role === 'gates_model_calls',
      metered: isMeteredWindow(window),
    }
  }
  const u = window.utilization
  switch (u.unit) {
    case 'fraction':
    case 'percent': {
      const used = utilizationToPct(u)
      return {
        kind: 'credit_or_note',
        label,
        displayLabel,
        text: `${pctLabel(used ?? 0)} 사용${roleNoteSuffix(window.role)}`,
        isCredit: false,
        exhausted: false,
        observedAt,
        meter: isMeteredWindow(window) && used !== null
          ? {
              remainingPct: Math.max(0, Math.min(100, 100 - used)),
              resetsAt: windowResetForDisplay(window, nowUnix),
            }
          : undefined,
      }
    }
    case 'usd':
      return {
        kind: 'credit_or_note',
        label,
        displayLabel,
        text: u.limit !== null ? `${formatUsd(u.value)} / ${formatUsd(u.limit)} 사용` : `${formatUsd(u.value)} 사용`,
        isCredit: true,
        exhausted: u.limit !== null && u.value >= u.limit,
        observedAt,
      }
    case 'credit_balance':
      return {
        kind: 'credit_or_note',
        label,
        displayLabel,
        text: `잔액 ${formatCreditBalance(u.remaining, u.total, u.currency)}`,
        isCredit: true,
        exhausted: u.remaining <= 0,
        observedAt,
      }
    case 'credit_unlimited':
      return { kind: 'credit_or_note', label, displayLabel, text: '무제한 크레딧', isCredit: true, exhausted: false, observedAt }
    case 'credit_overage':
      return {
        kind: 'credit_or_note',
        label,
        displayLabel,
        text: u.in_use ? '추가 크레딧 사용 중' : '추가 크레딧 활성',
        isCredit: true,
        exhausted: false,
        observedAt,
      }
    case 'credit_retracted':
      return { kind: 'credit_or_note', label, displayLabel, text: '잔액 보고 철회', isCredit: false, exhausted: false, observedAt }
  }
}

/** When the server looks at a held-back account again: the end of the last
 *  rest that holds it. A block with no rest left has none (`null`). */
function accountRecoveryAt(item: EnrichedQuotaScope): number | null {
  return item.usability.kind === 'held_back' ? item.usability.standing.until : null
}

function buildAccountRow(
  item: EnrichedQuotaScope,
  naming: CanonicalScopeNaming,
  nowUnix: number,
): AccountQuotaRow {
  const { scope } = item
  const groups = modelGroupLimits(scope.windows, nowUnix)
  const rawChips: AccountWindowChip[] = scope.windows.map((window) => {
    const { label: chipLabel, displayLabel } = windowLabels(window, scope.windows)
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
          displayLabel,
          isProviderLabel: window.window.kind === 'provider_label',
          remainingPct,
          spent: remainingPct <= 0,
          blockedByGroup: remainingPct > 0 && groups?.complete === true && !groups.relevant.has(window),
          resetsAt: windowResetForDisplay(window, nowUnix),
          observedAt: window.observed_at,
          durationSec: windowDurationSec(window.window),
          isBottleneck: false,
        }
      }
    }
    return noteChip(window, chipLabel, displayLabel, nowUnix)
  })

  const gatingChips = rawChips.filter(
    (chip, index): chip is Extract<AccountWindowChip, { kind: 'gating_pct' }> =>
      chip.kind === 'gating_pct' && (!groups || groups.relevant.has(scope.windows[index]!)),
  )
  // Standing determines usability. Group limits determine which of the
  // individual readings can represent the account's remaining allowance.
  const isUsable = item.isUsable

  const bottleneckCandidates = isUsable && !groups?.exhausted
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

  // A provider rate hold can make the account unavailable while every
  // window still has room. Keep those readings in the details.
  const displayedLimit = isUsable || bottleneckChip?.spent ? bottleneckChip : null
  const windows: readonly AccountWindowChip[] = rawChips
    .map((chip) => (chip === displayedLimit ? { ...chip, isBottleneck: true } : chip))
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
  // Only a window that gates calls makes the account wait on a reset; an
  // overage or a balance that aged out does not.
  const elapsedGatingChips = windows.filter((chip) => chip.kind === 'reset_elapsed' && chip.gatesCalls)
  const hasResetElapsed = elapsedGatingChips.length > 0
  const heldCreditChips = creditChips.filter((chip) => !chip.exhausted)
  const isCreditAccount = item.usability.kind === 'usable_credit' || item.usability.kind === 'usable_overage'
  const soonestRecoveryAt = isUsable ? null : accountRecoveryAt(item)

  let status: AccountEffectiveStatus
  let statusLabel: string
  let effectiveRemainingPct: number | null
  let summaryText: string
  let summaryObserved: RowObservation | null = null

  if (item.usability.kind === 'held_back') {
    const held = item.usability.standing
    status = 'unusable'
    effectiveRemainingPct = bottleneckChip !== null ? 0 : null
    // A hold with no rest left does not end on a clock: its cause says why.
    if (held.until === null) {
      statusLabel = standingShortLabel(held)
      summaryText = creditChips.length > 0
        ? `${statusLabel} · ${creditChips.map((chip) => chip.text).join(' · ')}`
        : statusLabel
      summaryObserved = oldestObservation(creditChips)
    } else if (bottleneckChip !== null && bottleneckChip.spent) {
      statusLabel = bottleneckChip.isProviderLabel ? '한도 소진' : `${bottleneckChip.label} 소진`
      summaryText = `${bottleneckChip.label} 0% 남음`
      summaryObserved = oldestObservation([bottleneckChip])
    } else if (bottleneckChip === null && creditChips.length > 0) {
      statusLabel = '잔액 소진'
      summaryText = creditChips.map((chip) => chip.text).join(' · ')
      summaryObserved = oldestObservation(creditChips)
    } else {
      statusLabel = standingShortLabel(held)
      summaryText = statusLabel
    }
  } else if (item.usability.kind === 'no_runtime') {
    status = 'unusable'
    statusLabel = NO_RUNTIME_LABEL
    effectiveRemainingPct = null
    summaryText = NO_RUNTIME_LABEL
  } else if (bottleneckChip !== null) {
    status = 'usable'
    statusLabel = '가용'
    effectiveRemainingPct = bottleneckChip.remainingPct
    summaryText = `${bottleneckChip.label} ${formatRemainingPct(bottleneckChip.remainingPct)} 남음`
    summaryObserved = oldestObservation([bottleneckChip])
  } else if (heldCreditChips.length > 0 || isCreditAccount) {
    status = 'credit'
    statusLabel = item.usability.kind === 'usable_overage' ? '추가 크레딧' : '크레딧'
    effectiveRemainingPct = null
    // A credit account whose every credit window aged out has no amount to show.
    summaryText = creditChips.length > 0
      ? creditChips.map((chip) => chip.text).join(' · ')
      : RESET_WITHOUT_OBSERVATION
    summaryObserved = oldestObservation(
      creditChips.length > 0 ? creditChips : windows.filter((chip) => chip.kind === 'reset_elapsed'),
    )
  } else if (hasResetElapsed) {
    // A window that gates calls reset unread: an empty balance beside it
    // does not say the account has nothing.
    status = 'reset_ready'
    statusLabel = '관측 대기'
    effectiveRemainingPct = null
    summaryText = RESET_WITHOUT_OBSERVATION
    summaryObserved = oldestObservation(elapsedGatingChips)
  } else if (creditChips.length > 0) {
    status = 'credit'
    statusLabel = '크레딧'
    effectiveRemainingPct = null
    summaryText = creditChips.map((chip) => chip.text).join(' · ')
    summaryObserved = oldestObservation(creditChips)
  } else {
    status = 'note_only'
    statusLabel = '가용'
    effectiveRemainingPct = null
    // A metered window is drawn under its own name below the row; its
    // text is not repeated here without one.
    summaryText = windows
      .map((chip) => (!isMeteredChip(chip) && (chip.kind === 'credit_or_note' || chip.kind === 'reset_elapsed') ? chip.text : ''))
      .filter((t) => t.length > 0)
      .join(' · ') || '가용'
    summaryObserved = oldestObservation(
      windows.filter((chip) => chip.kind === 'credit_or_note' && !isMeteredChip(chip)),
    )
  }

  return {
    scopeId: scope.scope_id,
    poolId: naming.poolId,
    label: naming.accountLabel,
    primaryLabel: naming.primaryLabel,
    planSummary: naming.planSummary,
    memberLabel: naming.memberLabel,
    providerTitle: naming.providerTitle,
    credentialKind: credentialKindLabel(scope.credential_source),
    isUsable,
    status,
    statusLabel,
    effectiveRemainingPct,
    bottleneckLabel: displayedLimit?.label ?? null,
    bottleneckDisplayLabel: displayedLimit?.displayLabel ?? null,
    bottleneckResetAt: displayedLimit?.resetsAt ?? null,
    soonestRecoveryAt,
    windows,
    summaryText,
    summaryObserved,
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
    // A credit row whose credit windows aged out shows no amount.
    .filter((acc) => acc.windows.some((chip) => chip.kind === 'credit_or_note' && chip.isCredit))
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
    parts.push(`${RESET_WITHOUT_OBSERVATION} ${resetReadyCount}`)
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
        (acc) => acc.enriched.usability.kind === 'held_back' && acc.enriched.usability.standing.until === null,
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
