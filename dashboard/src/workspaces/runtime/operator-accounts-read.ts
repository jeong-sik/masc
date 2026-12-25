/**
 * The operator's provider accounts, which only an Admin reads. Three reads
 * sit behind the same permission:
 *
 * - `Query.runtimeAccounts` via Relay GraphQL: each account's usage windows,
 *   where its credential lives, and the runtimes that use it.
 * - `Query.providerUsageHistory(days: 1 | 7 | 14)` via Relay GraphQL: the daily
 *   readings of the same accounts, joined by `scope_id`.
 * - `Query.runtimeMetrics` via Relay GraphQL: the calls of every runtime over
 *   the last 24 hours (`api/runtime-metrics.ts`).
 *
 * A session that is not Admin sends none of them; the server would answer
 * with a `FORBIDDEN` denial. A `FORBIDDEN` denial to an Admin session is a
 * failed read like any other: the Relay transport classifies
 * `extensions.code === 'FORBIDDEN'` as `kind: 'forbidden'` and re-checks the
 * role via `/api/v1/auth/whoami`, and a session that lost Admin moves to a
 * new epoch, where these reads answer absent.
 *
 * Every screen reads through these functions, so each answer has one cache
 * entry whichever screen opens first. Quotas and Efficiency read the accounts
 * and their usage history; Quotas and Pulse read the runtime metrics; Pulse
 * reads the accounts too, and no usage history.
 */

import { graphql } from 'relay-runtime'
import type {
  OperatorAccountsReadRuntimeAccountsQuery,
  OperatorAccountsReadRuntimeAccountsQuery$data,
} from '../../__generated__/OperatorAccountsReadRuntimeAccountsQuery.graphql'
import { authSession, canAccessAdmin, type AuthSession } from '../../core/auth'
import { fetchRelayQuery } from '../../core/relay-environment'
import type { ApiError } from '../../core/transport'
import {
  observedAbsent,
  resourceCache,
  type FetchReason,
  type Observed,
} from '../../core/resource-cache'
import {
  fetchProviderUsageHistory,
  type ProviderUsageHistoryResponse,
} from '../../api/provider-usage-history'
import { fetchRuntimeMetrics, type RuntimeMetrics24hSnapshot } from '../../api/runtime-metrics'
import { err, ok, type Result } from '../../lib/result'
import { knownOwnLimit } from './own-limit-words'
import { OPENCODE_GO_USAGE_SOURCE } from './types'
import type {
  ProviderCredentialSource,
  ProviderUsageScope,
  ProviderUsageUtilization,
  ProviderUsageWindow,
  ProviderUsageWindowKind,
  RuntimeAccountsPayload,
  RuntimeCredentialState,
  RuntimeStanding,
  StandingCause,
  StandingState,
} from './types'

const RUNTIME_ACCOUNTS_KEY = 'runtime:accounts'

/** The accounts document changes when a usage report is recorded
 *  (`provider_usage`) or the runtime config changes, which adds, drops or
 *  re-points accounts (`runtime_config`, which the observer also derives from
 *  every `runtime_config_changed` event). The `runtime_resolved` observation
 *  also comes for every standing change, which moves the runtime document,
 *  not this one, so it is not a topic here. */
export const RUNTIME_ACCOUNTS_TOPICS: readonly string[] = [
  'provider_usage',
  'runtime_config',
]

const PROVIDER_USAGE_HISTORY_TOPICS: readonly string[] = ['provider_usage']

const RUNTIME_METRICS_KEY = 'runtime:metrics:24h'
export const RUNTIME_METRICS_TOPICS: readonly string[] = ['runtime_metrics', 'model_metrics', 'telemetry']

const NEEDS_ADMIN = 'operator_accounts_need_admin'

/** The line a session that is not Admin sees where the operator accounts are. */
export const OPERATOR_ACCOUNTS_ADMIN_ONLY = '운영자 계정 한도는 admin 만 봅니다'

const operatorAccountsReadRuntimeAccountsQuery = graphql`
  query OperatorAccountsReadRuntimeAccountsQuery {
    runtimeAccounts {
      label
      scopeId
      credentialSource {
        __typename
        ... on RuntimeAccountCredentialEnv {
          name
        }
        ... on RuntimeAccountCredentialFile {
          path
        }
        ... on RuntimeAccountCredentialOfficialClientHome {
          client
          home
        }
        ... on RuntimeAccountCredentialProviderRow {
          provider
        }
      }
      runtimeIds
      credentialState
      providers {
        providerId
        displayName
      }
      usage {
        __typename
        ... on RuntimeAccountUsageNotReported {
          since
        }
        ... on RuntimeAccountUsageReportedNoWindows {
          source
          observedAt
        }
        ... on RuntimeAccountUsageReported {
          windows {
            limitId
            modelGroup {
              index
              count
            }
            window {
              __typename
              ... on UsageWindowKindNamed {
                name
              }
              ... on UsageWindowKindMinutes {
                minutes
              }
              ... on UsageWindowKindLabel {
                label
                limit
              }
            }
            utilization {
              __typename
              ... on UsageUtilizationFraction {
                fraction
              }
              ... on UsageUtilizationPercent {
                percent
              }
              ... on UsageUtilizationUsd {
                used
                limit
              }
              ... on UsageUtilizationCreditBalance {
                currency
                total
                remaining
              }
              ... on UsageUtilizationCreditMark {
                mark
              }
              ... on UsageUtilizationCreditOverage {
                inUse
              }
            }
            resetsAt
            observedAt
            source
            role
          }
        }
      }
      standing {
        state
        cause
        until {
          at
          by
        }
      }
      accountFactNotedAt
    }
  }
`

type RelayRuntimeAccount = OperatorAccountsReadRuntimeAccountsQuery$data['runtimeAccounts'][number]
type RelayUsageReported = Extract<RelayRuntimeAccount['usage'], { readonly __typename: 'RuntimeAccountUsageReported' }>
type RelayUsageWindow = RelayUsageReported['windows'][number]
type RelayStanding = NonNullable<RelayRuntimeAccount['standing']>

function runtimeAccountsDecodeError(detail: string): ApiError {
  return {
    kind: 'decode',
    status: 200,
    code: 'invalid_runtime_accounts',
    message: `Query.runtimeAccounts: ${detail}`,
    retryable: false,
  }
}

function mapCredentialState(
  raw: RelayRuntimeAccount['credentialState'],
): RuntimeCredentialState | null {
  switch (raw) {
    case 'CONFIGURED':
      return 'configured'
    case 'NOT_REQUIRED':
      return 'not_required'
    case 'CLIENT_MANAGED':
      return 'client_managed'
    case 'PERSON_SCOPED':
      return 'person_scoped'
    case 'MISSING':
      return 'missing'
    case 'UNCONFIGURED':
      return 'unconfigured'
    default: {
      const _: '%future added value' = raw
      void _
      return null
    }
  }
}

function mapCredentialSource(
  raw: RelayRuntimeAccount['credentialSource'],
): Result<ProviderCredentialSource, ApiError> {
  switch (raw.__typename) {
    case 'RuntimeAccountCredentialEnv':
      return ok({ kind: 'env', name: raw.name })
    case 'RuntimeAccountCredentialFile':
      return ok({ kind: 'file', path: raw.path })
    case 'RuntimeAccountCredentialOfficialClientHome':
      return ok({ kind: 'official_client_home', client: raw.client, home: raw.home })
    case 'RuntimeAccountCredentialProviderRow':
      return ok({ kind: 'provider_row', provider: raw.provider })
    default: {
      const _: '%other' = raw.__typename
      return err(runtimeAccountsDecodeError(`알 수 없는 credentialSource 분기: ${String(_)}`))
    }
  }
}

function mapUsageSource(raw: RelayUsageWindow['source']): string | null {
  switch (raw) {
    case 'CLAUDE_CODE_RATE_LIMIT_EVENT':
      return 'claude_code.rate_limit_event'
    case 'CODEX_ACCOUNT_RATE_LIMITS_UPDATED':
      return 'codex.account_rate_limits_updated'
    case 'CODEX_ACCOUNT_RATE_LIMITS_READ':
      return 'codex.account_rate_limits_read'
    case 'OPENROUTER_KEY_READ':
      return 'openrouter.key'
    case 'OPENROUTER_CREDITS_READ':
      return 'openrouter.credits'
    case 'ZAI_QUOTA_LIMIT_READ':
      return 'zai.quota_limit'
    case 'KIMI_CODING_USAGES_READ':
      return 'kimi_coding.usages'
    case 'OLLAMA_BALANCE_READ':
      return 'ollama.balance'
    case 'DEEPSEEK_BALANCE_READ':
      return 'deepseek.balance'
    case 'ANTIGRAVITY_USAGE_READ':
      return 'antigravity.usage'
    case 'MUSE_USAGE_READ':
      return 'muse.usage'
    case 'OPENCODE_GO_USAGE_READ':
      return OPENCODE_GO_USAGE_SOURCE
    default: {
      const _: '%future added value' = raw
      void _
      return null
    }
  }
}

function mapUsageRole(
  raw: RelayUsageWindow['role'],
): ProviderUsageWindow['role'] | null {
  switch (raw) {
    case 'GATES_MODEL_CALLS':
      return 'gates_model_calls'
    case 'COUNTS_OTHER_USE':
      return 'counts_other_use'
    case 'DISPLAY_ONLY_CREDIT':
      return 'display_only_credit'
    case 'UNCLASSIFIED_LIMIT':
      return 'unclassified_limit'
    default: {
      const _: '%future added value' = raw
      void _
      return null
    }
  }
}

function mapUsageWindowKind(
  raw: RelayUsageWindow['window'],
): Result<ProviderUsageWindowKind, ApiError> {
  switch (raw.__typename) {
    case 'UsageWindowKindNamed':
      switch (raw.name) {
        case 'FIVE_HOUR':
          return ok({ kind: 'five_hour' })
        case 'SEVEN_DAY':
          return ok({ kind: 'seven_day' })
        default: {
          const _: '%future added value' = raw.name
          return err(runtimeAccountsDecodeError(`알 수 없는 UsageWindowName: ${String(_)}`))
        }
      }
    case 'UsageWindowKindMinutes':
      return ok({ kind: 'duration_minutes', minutes: raw.minutes })
    case 'UsageWindowKindLabel': {
      const limit = knownOwnLimit(raw.limit)
      return ok(limit === null ? { kind: 'provider_label', label: raw.label } : { kind: 'own_limit', limit, label: raw.label })
    }
    default: {
      const _: '%other' = raw.__typename
      return err(runtimeAccountsDecodeError(`알 수 없는 UsageWindowKind 분기: ${String(_)}`))
    }
  }
}

function mapUsageUtilization(
  raw: RelayUsageWindow['utilization'],
): Result<ProviderUsageUtilization, ApiError> {
  switch (raw.__typename) {
    case 'UsageUtilizationFraction':
      return ok({ unit: 'fraction', value: raw.fraction })
    case 'UsageUtilizationPercent':
      return ok({ unit: 'percent', value: raw.percent })
    case 'UsageUtilizationUsd':
      return ok({ unit: 'usd', value: raw.used, limit: raw.limit ?? null })
    case 'UsageUtilizationCreditBalance':
      return ok({
        unit: 'credit_balance',
        currency: raw.currency,
        total: raw.total ?? null,
        remaining: raw.remaining,
      })
    case 'UsageUtilizationCreditOverage':
      return ok({ unit: 'credit_overage', in_use: raw.inUse })
    case 'UsageUtilizationCreditMark':
      switch (raw.mark) {
        case 'UNLIMITED':
          return ok({ unit: 'credit_unlimited' })
        case 'RETRACTED':
          return ok({ unit: 'credit_retracted' })
        default: {
          const _: '%future added value' = raw.mark
          return err(runtimeAccountsDecodeError(`알 수 없는 UsageCreditMark: ${String(_)}`))
        }
      }
    default: {
      const _: '%other' = raw.__typename
      return err(runtimeAccountsDecodeError(`알 수 없는 UsageUtilization 분기: ${String(_)}`))
    }
  }
}

function mapStandingState(raw: RelayStanding['state']): StandingState | null {
  switch (raw) {
    case 'BLOCKED_ACCOUNT':
      return 'blocked_account'
    case 'DEFERRED':
      return 'deferred'
    case 'BLOCKED':
      return 'blocked'
    case 'VERIFIED':
      return 'verified'
    case 'UNVERIFIED':
      return 'unverified'
    default: {
      const _: '%future added value' = raw
      void _
      return null
    }
  }
}

function mapStandingCause(
  raw: NonNullable<RelayStanding['cause']>,
): StandingCause | null {
  switch (raw) {
    case 'RATE':
      return 'rate'
    case 'WINDOW':
      return 'window'
    case 'PAYMENT':
      return 'payment'
    case 'CREDENTIAL':
      return 'credential'
    case 'PROVIDER':
      return 'provider'
    case 'CONNECTION':
      return 'connection'
    case 'REQUEST':
      return 'request'
    case 'KEY_MISSING':
      return 'key_missing'
    case 'PROGRAM_MISSING':
      return 'program_missing'
    default: {
      const _: '%future added value' = raw
      void _
      return null
    }
  }
}

function mapStandingUntilBy(
  raw: NonNullable<RelayStanding['until']>['by'],
): NonNullable<RuntimeStanding['until_by']> | null {
  switch (raw) {
    case 'PROVIDER':
      return 'provider'
    case 'MASC':
      return 'masc'
    default: {
      const _: '%future added value' = raw
      void _
      return null
    }
  }
}

function mapStanding(raw: RelayRuntimeAccount['standing']): Result<RuntimeStanding | null, ApiError> {
  if (raw === null || raw === undefined) return ok(null)
  const state = mapStandingState(raw.state)
  if (state === null) {
    return err(runtimeAccountsDecodeError(`알 수 없는 standing.state: ${String(raw.state)}`))
  }
  let cause: StandingCause | null = null
  if (raw.cause !== null && raw.cause !== undefined) {
    const mappedCause = mapStandingCause(raw.cause)
    if (mappedCause === null) {
      return err(runtimeAccountsDecodeError(`알 수 없는 standing.cause: ${String(raw.cause)}`))
    }
    cause = mappedCause
  }
  let until: number | null = null
  let until_by: RuntimeStanding['until_by'] = null
  if (raw.until !== null && raw.until !== undefined) {
    if (typeof raw.until.at !== 'number' || !Number.isFinite(raw.until.at)) {
      return err(runtimeAccountsDecodeError('standing.until.at 이 숫자가 아닙니다.'))
    }
    const mappedBy = mapStandingUntilBy(raw.until.by)
    if (mappedBy === null) {
      return err(runtimeAccountsDecodeError(`알 수 없는 standing.until.by: ${String(raw.until.by)}`))
    }
    until = raw.until.at
    until_by = mappedBy
  }
  return ok({ state, cause, until, until_by })
}

function mapUsageWindow(raw: RelayUsageWindow): Result<ProviderUsageWindow, ApiError> {
  const windowKind = mapUsageWindowKind(raw.window)
  if (!windowKind.ok) return windowKind
  const utilization = mapUsageUtilization(raw.utilization)
  if (!utilization.ok) return utilization
  const source = mapUsageSource(raw.source)
  if (source === null) {
    return err(runtimeAccountsDecodeError(`알 수 없는 UsageSource: ${String(raw.source)}`))
  }
  const role = mapUsageRole(raw.role)
  if (role === null) {
    return err(runtimeAccountsDecodeError(`알 수 없는 UsageWindowRole: ${String(raw.role)}`))
  }
  let model_group: { readonly index: number; readonly count: number } | null | undefined
  if (raw.modelGroup !== null && raw.modelGroup !== undefined) {
    const { index, count } = raw.modelGroup
    if (
      !Number.isInteger(index)
      || index < 0
      || !Number.isInteger(count)
      || count <= 0
      || index >= count
    ) {
      return err(runtimeAccountsDecodeError(`올바르지 않은 modelGroup: index=${String(index)}, count=${String(count)}`))
    }
    model_group = { index, count }
  } else {
    model_group = null
  }
  return ok({
    limit_id: raw.limitId ?? null,
    model_group,
    window: windowKind.value,
    utilization: utilization.value,
    resets_at: raw.resetsAt ?? null,
    observed_at: raw.observedAt,
    source,
    role,
  })
}

export function mapRuntimeAccountsData(
  rows: OperatorAccountsReadRuntimeAccountsQuery$data['runtimeAccounts'] | null | undefined,
): Result<RuntimeAccountsPayload, ApiError> {
  if (!Array.isArray(rows)) {
    return err(runtimeAccountsDecodeError('runtimeAccounts 배열이 누락되었습니다.'))
  }
  const scopes: ProviderUsageScope[] = []
  let since = 0
  let hasSince = false

  for (let idx = 0; idx < rows.length; idx += 1) {
    const row = rows[idx]
    if (!row || typeof row.label !== 'string' || typeof row.scopeId !== 'string') {
      return err(runtimeAccountsDecodeError(`runtimeAccounts[${idx}] 항목이 올바르지 않습니다.`))
    }
    const credSource = mapCredentialSource(row.credentialSource)
    if (!credSource.ok) return credSource
    const credState = mapCredentialState(row.credentialState)
    if (credState === null) {
      return err(runtimeAccountsDecodeError(`알 수 없는 credentialState: ${String(row.credentialState)}`))
    }
    const standing = mapStanding(row.standing)
    if (!standing.ok) return standing
    const accountFactNotedAt = row.accountFactNotedAt ?? null
    if (accountFactNotedAt !== null && !Number.isFinite(accountFactNotedAt)) {
      return err(runtimeAccountsDecodeError('accountFactNotedAt 이 숫자가 아닙니다.'))
    }
    if (!Array.isArray(row.runtimeIds) || !Array.isArray(row.providers)) {
      return err(runtimeAccountsDecodeError(`runtimeAccounts[${idx}] runtimeIds 또는 providers 가 배열이 아닙니다.`))
    }
    const providers = row.providers.map((p: RelayRuntimeAccount['providers'][number]) => ({
      id: p.providerId,
      display_name: p.displayName,
    }))

    const usage = row.usage
    switch (usage.__typename) {
      case 'RuntimeAccountUsageNotReported': {
        if (!hasSince && typeof usage.since === 'number' && Number.isFinite(usage.since)) {
          since = usage.since
          hasSince = true
        }
        scopes.push({
          scope: row.label,
          scope_id: row.scopeId,
          credential_source: credSource.value,
          runtime_ids: [...row.runtimeIds],
          credential_state: credState,
          providers,
          state: 'not_reported_since_start',
          windows: [],
          standing: standing.value,
          account_fact_noted_at: accountFactNotedAt,
        })
        break
      }
      case 'RuntimeAccountUsageReportedNoWindows': {
        const mappedSource = mapUsageSource(usage.source)
        if (mappedSource === null) {
          return err(runtimeAccountsDecodeError(`알 수 없는 usage.source: ${String(usage.source)}`))
        }
        scopes.push({
          scope: row.label,
          scope_id: row.scopeId,
          credential_source: credSource.value,
          runtime_ids: [...row.runtimeIds],
          credential_state: credState,
          providers,
          state: 'reported_no_windows',
          observed_at: usage.observedAt,
          source: mappedSource,
          windows: [],
          standing: standing.value,
          account_fact_noted_at: accountFactNotedAt,
        })
        break
      }
      case 'RuntimeAccountUsageReported': {
        if (!Array.isArray(usage.windows)) {
          return err(runtimeAccountsDecodeError(`runtimeAccounts[${idx}].usage.windows 가 배열이 아닙니다.`))
        }
        const windows: ProviderUsageWindow[] = []
        for (const win of usage.windows) {
          const mapped = mapUsageWindow(win)
          if (!mapped.ok) return mapped
          windows.push(mapped.value)
        }
        scopes.push({
          scope: row.label,
          scope_id: row.scopeId,
          credential_source: credSource.value,
          runtime_ids: [...row.runtimeIds],
          credential_state: credState,
          providers,
          state: 'reported',
          windows,
          standing: standing.value,
          account_fact_noted_at: accountFactNotedAt,
        })
        break
      }
      default: {
        const _: '%other' = usage.__typename
        return err(runtimeAccountsDecodeError(`알 수 없는 RuntimeAccountUsage 분기: ${String(_)}`))
      }
    }
  }

  return ok({
    generated_at_iso: new Date().toISOString(),
    source: '/graphql',
    provider_usage_windows_since: since,
    provider_usage_windows: scopes,
  })
}

export function canReadOperatorAccounts(session: AuthSession): boolean {
  return canAccessAdmin(session)
}

export function loadRuntimeAccounts(reason: FetchReason): Promise<Observed<RuntimeAccountsPayload>> {
  if (!canReadOperatorAccounts(authSession.peek())) {
    return Promise.resolve(observedAbsent(NEEDS_ADMIN))
  }
  return resourceCache.fetch<RuntimeAccountsPayload>(
    RUNTIME_ACCOUNTS_KEY,
    async (signal) => {
      const res = await fetchRelayQuery<OperatorAccountsReadRuntimeAccountsQuery>(
        operatorAccountsReadRuntimeAccountsQuery,
        {},
        { signal },
      )
      if (!res.ok) return res
      return mapRuntimeAccountsData(res.value.runtimeAccounts)
    },
    // A passing error (a 5xx, a dropped connection) keeps the last accounts
    // read, marked stale with the error, as Pulse kept them when they came in
    // the runtime document.
    { ttlMs: 15_000, topics: RUNTIME_ACCOUNTS_TOPICS, reason, retainOnRetryableError: true },
  )
}

/** A session that lost Admin after the read sees no account. */
export function readRuntimeAccounts(): Observed<RuntimeAccountsPayload> {
  if (!canReadOperatorAccounts(authSession.value)) return observedAbsent(NEEDS_ADMIN)
  return resourceCache.observe<RuntimeAccountsPayload>(RUNTIME_ACCOUNTS_KEY).value
}

function providerUsageHistoryKey(days: 1 | 7 | 14): string {
  return `runtime:provider-usage-history:${days}`
}

export function loadProviderUsageHistory(
  days: 1 | 7 | 14,
  reason: FetchReason,
): Promise<Observed<ProviderUsageHistoryResponse>> {
  if (!canReadOperatorAccounts(authSession.peek())) {
    return Promise.resolve(observedAbsent(NEEDS_ADMIN))
  }
  return resourceCache.fetch<ProviderUsageHistoryResponse>(
    providerUsageHistoryKey(days),
    (signal) => fetchProviderUsageHistory(days, { signal }),
    { ttlMs: 30_000, topics: PROVIDER_USAGE_HISTORY_TOPICS, reason },
  )
}

export function readProviderUsageHistory(days: 1 | 7 | 14): Observed<ProviderUsageHistoryResponse> {
  if (!canReadOperatorAccounts(authSession.value)) return observedAbsent(NEEDS_ADMIN)
  return resourceCache.observe<ProviderUsageHistoryResponse>(providerUsageHistoryKey(days)).value
}

export function loadRuntimeMetrics(reason: FetchReason): Promise<Observed<RuntimeMetrics24hSnapshot>> {
  if (!canReadOperatorAccounts(authSession.peek())) {
    return Promise.resolve(observedAbsent(NEEDS_ADMIN))
  }
  return resourceCache.fetch<RuntimeMetrics24hSnapshot>(
    RUNTIME_METRICS_KEY,
    (signal) => fetchRuntimeMetrics({ signal }),
    { ttlMs: 30_000, topics: RUNTIME_METRICS_TOPICS, reason },
  )
}

/** A passing failure keeps the last day's calls on the screen. */
export function readRuntimeMetrics(): Observed<RuntimeMetrics24hSnapshot> {
  if (!canReadOperatorAccounts(authSession.value)) return observedAbsent(NEEDS_ADMIN)
  return resourceCache.observeKeepingLastValue<RuntimeMetrics24hSnapshot>(RUNTIME_METRICS_KEY).value
}
