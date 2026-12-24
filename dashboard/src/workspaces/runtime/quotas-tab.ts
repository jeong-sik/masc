/**
 * Observability → Quotas: three tabs over one set of reads (RFC
 * quotas-says-who-works-what-is-usable-and-when-limits-free, D1).
 *
 * - 지금 (quotas-now-view.ts): whether Keepers can work, the runtimes resting,
 *   and the requests running now.
 * - 한도 (quotas-limits-view.ts): what each account has left; a row opens
 *   the account drawer (quotas-account-drawer.ts).
 * - 사용량 (quotas-usage-view.ts): tokens over 24 hours and the provider usage
 *   history over the time window.
 * - This file reads for all three and draws the tab bar, so a tab switch does
 *   not read again. The header says when the tab's oldest read arrived, or
 *   that a re-read failed and when the last one succeeded (D11,
 *   quotas-freshness.ts). Operator accounts (GET /api/v1/runtime/accounts), their
 *   usage history (GET /api/v1/dashboard/provider-usage-history?days=1|7|14)
 *   and the metrics (GraphQL Query.runtimeMetrics) are Admin reads (operator-accounts-read.ts), so a member
 *   has the now tab alone.
 * - Keys and CLI logins are not managed here: a member's own in Account →
 *   모델 계정, the host's in Settings → Providers & Models (credentialsPath).
 */

import { html } from '../../lib/html'
import { NAV_L2_SEGMENT_COPY, resolveCopy } from '../../lib/copy'
import { useManualTabs } from '../../components/primitives/use-manual-tabs'
import { useEffect, useMemo, useRef, useState } from 'react'
import { graphql } from 'relay-runtime'
import type {
  QuotasTabKeeperCostsQuery,
  QuotasTabKeeperCostsQuery$data,
} from '../../__generated__/QuotasTabKeeperCostsQuery.graphql'
import type {
  QuotasTabKeeperGatewaySpendQuery,
  QuotasTabKeeperGatewaySpendQuery$data,
} from '../../__generated__/QuotasTabKeeperGatewaySpendQuery.graphql'
import type {
  QuotasTabRuntimeMetricsQuery,
  QuotasTabRuntimeMetricsQuery$data,
} from '../../__generated__/QuotasTabRuntimeMetricsQuery.graphql'
import { fetchRelayQuery } from '../../core/relay-environment'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import {
  authSession,
  canAccessAdmin,
  canAccessMemberWorkspace,
  currentSessionEpoch,
  extractObserverTopics,
  formatObserved,
  isEpochCurrent,
  markViewSynced,
  resourceCache,
  sessionEpoch,
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
  timeWindow,
  timeWindowProviderDays,
  type AuthSession,
  type Observed,
} from '../../core'
import { followReads } from '../../core/observer-notice'
import { RefreshButton } from '../../components/primitives'
import { restClockDelayMs, someRestIsOver } from './quota-rest-groups'
import { loadSetupInventory, SETUP_INVENTORY_KEY } from './setup-inventory-read'
import { loadGraphqlHiveStatus, readGraphqlHiveStatus } from './graphql-hive-status-read'
import {
  canReadOperatorAccounts,
  loadProviderUsageHistory,
  loadRuntimeAccounts,
  readProviderUsageHistory,
  readRuntimeAccounts,
  RUNTIME_ACCOUNTS_TOPICS,
} from './operator-accounts-read'
import {
  enrichQuotaScopes,
  type EnrichedQuotaScope,
  type PairedCacheInput,
  type RuntimeCallMetricRow,
  type RuntimeMetricBucket,
  type RuntimeMetrics24hSnapshot,
} from './quota-scope-view'
import type { QuotasOverviewProps } from './quotas-overview'
import type { OverviewRead } from './quotas-overview-parts'
import { QuotasLimitsView } from './quotas-limits-view'
import { QuotasNowView } from './quotas-now-view'
import { loadRunningLaneRuns, readRunningLaneRuns } from './use-running-lane-runs'
import { QuotasUsageView } from './quotas-usage-view'
import { scopeReportsOpencodeGoUsage } from './quotas-gateway-spend'
import { freshnessText, tabFreshness } from './quotas-freshness'
import {
  loadRuntimeResolved,
  RUNTIME_RESOLVED_KEY,
  RUNTIME_RESOLVED_NOTICES,
  RUNTIME_RESOLVED_READS,
  RUNTIME_RESOLVED_TTL_MS,
  type KeeperCostsPayload,
  type KeeperGatewaySpendPayload,
  type ProviderUsageHistoryResponse,
  type RuntimeAccountsPayload,
  type RuntimeResolvedPayload,
  type SetupAccountEmail,
  type SetupInventoryPayload,
  type WorkspaceViewProps,
} from './types'
import { parseQuotasView, QUOTAS_VIEWS, quotasPath, ROUTE, type QuotasView } from '../../routes/paths'

/** Distinct from Efficiency's `'runtime:keeper-costs:24h'` cache key so
 *  Quotas's narrower `Query.keeperCosts` selection (without `p95_latency_ms`)
 *  never overwrites Efficiency's full entry. */
const QUOTAS_KEEPER_COSTS_KEY = 'runtime:quotas:keeper-costs:24h'

const quotasTabKeeperCostsQuery = graphql`
  query QuotasTabKeeperCostsQuery($windowMinutes: Int!) {
    keeperCosts(windowMinutes: $windowMinutes) {
      windowMinutes
      generatedAt
      keepers {
        keeperName
        recordsRead
        sampleCount
        totalTokens
        totalCostUsd
        tokensSamples {
          reported
        }
        costSamples {
          reported
          unreported
        }
      }
    }
  }
`

function mapQuotasKeeperCosts(
  data: QuotasTabKeeperCostsQuery$data['keeperCosts'] | null | undefined,
): Result<KeeperCostsPayload, ApiError> {
  if (!data || !Array.isArray(data.keepers)) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'invalid_keeper_costs',
      message: 'Query.keeperCosts: "keepers" 는 배열이어야 합니다.',
      retryable: false,
    })
  }
  return ok({
    window_minutes: data.windowMinutes,
    generated_at: data.generatedAt,
    keepers: data.keepers.map((k) => ({
      keeper_name: k.keeperName,
      records_read: k.recordsRead,
      sample_count: k.sampleCount,
      total_tokens: k.totalTokens ?? null,
      total_cost_usd: k.totalCostUsd ?? null,
      total_input_tokens: null,
      total_output_tokens: null,
      tokens_reported_samples: k.tokensSamples.reported,
      cost_reported_samples: k.costSamples.reported,
      cost_unreported_samples: k.costSamples.unreported,
      p50_latency_ms: null,
      p95_latency_ms: null,
    })),
  })
}

/** The days of the OpenCode Go table. The server refuses more days than the
 *  ledger keeps (`maintenance.jsonl_retention_days`). */
const GATEWAY_SPEND_WINDOW_DAYS = 7
const GATEWAY_SPEND_TTL_MS = 60_000
const QUOTAS_GATEWAY_SPEND_KEY = `runtime:quotas:gateway-spend:${GATEWAY_SPEND_WINDOW_DAYS}d`

const quotasTabKeeperGatewaySpendQuery = graphql`
  query QuotasTabKeeperGatewaySpendQuery($days: Int!) {
    keeperGatewaySpend(days: $days) {
      firstDay
      lastDay
      daysWithRows
      rows {
        keeperName
        billingSource
        requests
        requestsWithAllowance
        allowanceUsd
      }
    }
  }
`

function mapQuotasKeeperGatewaySpend(
  data: QuotasTabKeeperGatewaySpendQuery$data['keeperGatewaySpend'] | null | undefined,
): Result<KeeperGatewaySpendPayload, ApiError> {
  if (!data || !Array.isArray(data.rows)) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'invalid_keeper_gateway_spend',
      message: 'Query.keeperGatewaySpend: "rows" 는 배열이어야 합니다.',
      retryable: false,
    })
  }
  return ok({
    first_day: data.firstDay,
    last_day: data.lastDay,
    days_with_rows: data.daysWithRows,
    rows: data.rows.map((row) => ({
      keeper_name: row.keeperName,
      billing_source: row.billingSource ?? null,
      requests: row.requests,
      requests_with_allowance: row.requestsWithAllowance,
      allowance_usd: row.allowanceUsd,
    })),
  })
}

const quotasTabRuntimeMetricsQuery = graphql`
  query QuotasTabRuntimeMetricsQuery {
    runtimeMetrics {
      __typename
      ... on RuntimeMetricsReady {
        observedAt
        windowMinutes
        bucketMinutes
        attributedEntries
        attributedReadings
        unattributedEntries
        runtimes {
          runtimeId
          entryCount
          readingCount
          errorCount
          totalInputTokens
          totalOutputTokens
          cachedInput {
            inputTokens
            cacheReadTokens
            sampleCount
          }
          totalCostUsd
          p50LatencyMs
          p95LatencyMs
          buckets {
            tsStart
            entryCount
            errorCount
            inputTokens
            outputTokens
            cacheReadTokens
            cachedInput {
              inputTokens
              cacheReadTokens
              sampleCount
            }
          }
        }
      }
      ... on RuntimeMetricsUnavailable {
        cause
      }
    }
  }
`

function nonNegativeInt(val: number | null | undefined): number {
  return typeof val === 'number' && Number.isFinite(val) && val >= 0 ? Math.trunc(val) : 0
}

function countOrNull(val: number | null | undefined): number | null {
  return typeof val === 'number' && Number.isFinite(val) && val >= 0 ? Math.trunc(val) : null
}

function finiteOrNull(val: number | null | undefined): number | null {
  return typeof val === 'number' && Number.isFinite(val) ? val : null
}

function mapRelayPairedCacheInput(
  raw: { readonly inputTokens: number; readonly cacheReadTokens: number; readonly sampleCount: number } | null | undefined,
): PairedCacheInput | null {
  if (!raw) return null
  const input = countOrNull(raw.inputTokens)
  const cacheRead = countOrNull(raw.cacheReadTokens)
  const samples = countOrNull(raw.sampleCount)
  if (input === null || cacheRead === null || samples === null) return null
  return { input_tokens: input, cache_read_tokens: cacheRead, sample_count: samples }
}

function mapQuotasRuntimeMetrics(
  data: QuotasTabRuntimeMetricsQuery$data['runtimeMetrics'] | null | undefined,
): Result<RuntimeMetrics24hSnapshot, ApiError> {
  if (!data) {
    return err({
      kind: 'decode',
      status: 200,
      code: 'invalid_runtime_metrics',
      message: 'Query.runtimeMetrics 응답이 비었습니다.',
      retryable: false,
    })
  }
  switch (data.__typename) {
    case 'RuntimeMetricsReady': {
      if (!Array.isArray(data.runtimes)) {
        return err({
          kind: 'decode',
          status: 200,
          code: 'invalid_runtime_metrics',
          message: 'Query.runtimeMetrics: "runtimes" 는 배열이어야 합니다.',
          retryable: false,
        })
      }
      const runtimes: RuntimeCallMetricRow[] = []
      for (const item of data.runtimes) {
        const runtimeId = typeof item.runtimeId === 'string' && item.runtimeId.trim().length > 0
          ? item.runtimeId.trim()
          : null
        if (!runtimeId) continue
        const buckets: RuntimeMetricBucket[] = []
        if (Array.isArray(item.buckets)) {
          for (const b of item.buckets) {
            const start = finiteOrNull(b.tsStart)
            if (start === null) continue
            buckets.push({
              ts_start: start,
              entry_count: nonNegativeInt(b.entryCount),
              error_count: nonNegativeInt(b.errorCount),
              input_tokens: countOrNull(b.inputTokens),
              output_tokens: countOrNull(b.outputTokens),
              cache_read_tokens: countOrNull(b.cacheReadTokens),
              cached_input: mapRelayPairedCacheInput(b.cachedInput),
            })
          }
        }
        runtimes.push({
          runtime_id: runtimeId,
          entry_count: nonNegativeInt(item.entryCount),
          reading_count: nonNegativeInt(item.readingCount),
          error_count: nonNegativeInt(item.errorCount),
          total_input_tokens: finiteOrNull(item.totalInputTokens),
          total_output_tokens: finiteOrNull(item.totalOutputTokens),
          cached_input: mapRelayPairedCacheInput(item.cachedInput),
          total_cost_usd: finiteOrNull(item.totalCostUsd),
          p50_latency_ms: finiteOrNull(item.p50LatencyMs),
          p95_latency_ms: finiteOrNull(item.p95LatencyMs),
          buckets,
        })
      }
      return ok({
        state: 'ready',
        windowMinutes: nonNegativeInt(data.windowMinutes) || 1440,
        bucketMinutes: nonNegativeInt(data.bucketMinutes),
        observedAt: finiteOrNull(data.observedAt) ?? 0,
        attributedEntries: nonNegativeInt(data.attributedEntries),
        attributedReadings: nonNegativeInt(data.attributedReadings),
        unattributedEntries: nonNegativeInt(data.unattributedEntries),
        runtimes,
      })
    }
    case 'RuntimeMetricsUnavailable': {
      let reason: string
      switch (data.cause) {
        case 'DIRECTORY_UNAVAILABLE':
          reason = 'directory_unavailable'
          break
        case 'FILES_UNREADABLE':
          reason = 'files_unreadable'
          break
        case 'ROWS_INVALID':
          reason = 'rows_invalid'
          break
        default: {
          const _: '%future added value' = data.cause
          return err({
            kind: 'decode',
            status: 200,
            code: 'invalid_runtime_metrics',
            message: `알 수 없는 RuntimeMetricsUnavailableCause 값: ${String(_)}`,
            retryable: false,
          })
        }
      }
      return ok({ state: 'unavailable', reason })
    }
    default: {
      const _: '%other' = data.__typename
      return err({
        kind: 'decode',
        status: 200,
        code: 'invalid_runtime_metrics',
        message: `알 수 없는 RuntimeMetricsObservation 분기: ${String(_)}`,
        retryable: false,
      })
    }
  }
}

const QUOTAS_VIEW_LABEL: Readonly<Record<QuotasView, string>> = {
  now: '지금',
  limits: '한도',
  usage: '사용량',
}

/** Where this session manages provider credentials: an Admin the host's keys
 *  in Settings, a member their own in Account. */
function credentialsPath(session: AuthSession): string {
  return canAccessAdmin(session) ? `${ROUTE.settings}?section=providers` : ROUTE.accountProviders
}

/** The accounts part of the overview. The account drawer joins the accounts
 *  to the runtime document by runtime id, so they show once both are read. */
function accountsRead(
  accounts: Observed<RuntimeAccountsPayload>,
  resolved: Observed<RuntimeResolvedPayload>,
  enriched: readonly EnrichedQuotaScope[],
  adminOnly: boolean,
): OverviewRead<readonly EnrichedQuotaScope[]> {
  if (adminOnly) return { kind: 'admin_only' }
  if (accounts.kind === 'failed') return { kind: 'failed', message: `운영자 계정 조회 오류: ${accounts.error.message}` }
  if (resolved.kind === 'failed') return { kind: 'failed', message: `런타임 할당량 조회 오류: ${resolved.error.message}` }
  if (accounts.kind === 'loading' || resolved.kind === 'loading') return { kind: 'loading' }
  if (accounts.kind !== 'value') return { kind: 'unread', text: formatObserved(accounts) }
  if (resolved.kind !== 'value') return { kind: 'unread', text: formatObserved(resolved) }
  return { kind: 'ready', data: enriched }
}

function resolvedRead(obs: Observed<RuntimeResolvedPayload>): OverviewRead<RuntimeResolvedPayload> {
  switch (obs.kind) {
    case 'value':
      return { kind: 'ready', data: obs.data }
    case 'loading':
      return { kind: 'loading' }
    case 'failed':
      // The tab's alert says why.
      return { kind: 'unread', text: '런타임 목록을 읽지 못했습니다.' }
    case 'absent':
    case 'unreported':
      return { kind: 'unread', text: formatObserved(obs) }
  }
}

function metricsRead(
  obs: Observed<RuntimeMetrics24hSnapshot>,
  isAdmin: boolean,
): OverviewRead<RuntimeMetrics24hSnapshot> {
  if (!isAdmin) return { kind: 'admin_only' }
  switch (obs.kind) {
    case 'value':
      return { kind: 'ready', data: obs.data }
    case 'loading':
      return { kind: 'loading' }
    case 'failed':
      return { kind: 'failed', message: `24시간 런타임 기록 조회 오류: ${obs.error.message}` }
    case 'absent':
    case 'unreported':
      return { kind: 'unread', text: formatObserved(obs) }
  }
}

export function QuotasTab(props: WorkspaceViewProps) {
  const providerDays = timeWindowProviderDays(timeWindow.value)
  const session = authSession.value
  const epoch = sessionEpoch.value
  const canManagePersonal = canAccessMemberWorkspace(session)
  const canManageHost = canAccessAdmin(session)
  const adminLocked = !canManageHost
  const canManageProviders = canManagePersonal

  // Pulse reads the runtime document keeping its last value and Lanes does
  // not, so whose re-read failed decides what the entry holds. Quotas keeps
  // the last value in its own view either way: a re-read that fails and may
  // pass still draws the last answer, and the tab's head says it failed (D11).
  const resolvedObs = resourceCache.observeKeepingLastValue<RuntimeResolvedPayload>('runtime:resolved').value
  const accountsObs = readRuntimeAccounts()
  // Only a session that is not Admin sees who may read the accounts. A 403 to
  // an Admin session is a failed read; the role re-check it starts moves a
  // session that lost Admin to a new epoch, which lands here.
  const accountsAdminOnly = !canReadOperatorAccounts(session)
  const historyObs = readProviderUsageHistory(providerDays)
  const runtimeMetricsObs = resourceCache.observeKeepingLastValue<RuntimeMetrics24hSnapshot>('runtime:metrics:24h').value
  const keeperCostsObs = resourceCache.observe<KeeperCostsPayload>(QUOTAS_KEEPER_COSTS_KEY).value
  const gatewaySpendObs = resourceCache.observe<KeeperGatewaySpendPayload>(QUOTAS_GATEWAY_SPEND_KEY).value
  const hostInventoryObs = resourceCache.observe<SetupInventoryPayload>(SETUP_INVENTORY_KEY).value
  const laneRunsObs = readRunningLaneRuns()
  const hiveObs = readGraphqlHiveStatus()

  const [nowUnix, setNowUnix] = useState(() => Date.now() / 1000)
  const mountedRef = useRef(true)

  useEffect(() => {
    mountedRef.current = true
    const timer = window.setInterval(() => {
      setNowUnix(Date.now() / 1000)
    }, 30_000)
    return () => {
      mountedRef.current = false
      window.clearInterval(timer)
    }
  }, [])

  const loadAll = (reason: 'mount' | 'sse' | 'manual' = 'mount') => {
    const curSession = authSession.peek()
    if (!canAccessMemberWorkspace(curSession)) return Promise.resolve()
    const startEpoch = currentSessionEpoch()
    const jobs: Promise<unknown>[] = [
      resourceCache.fetch<RuntimeResolvedPayload>(
        RUNTIME_RESOLVED_KEY,
        loadRuntimeResolved,
        // A usage report moves the accounts, not the runtime document.
        { ttlMs: RUNTIME_RESOLVED_TTL_MS, topics: RUNTIME_RESOLVED_NOTICES, reason },
      ),
    ]

    if (canAccessAdmin(curSession)) {
      const accountsLoad = loadRuntimeAccounts(reason)
      jobs.push(
        accountsLoad,
        loadProviderUsageHistory(providerDays, reason),
        loadSetupInventory(reason),
        loadGraphqlHiveStatus(reason),
        resourceCache.fetch<RuntimeMetrics24hSnapshot>(
          'runtime:metrics:24h',
          async (signal) => {
            const res = await fetchRelayQuery<QuotasTabRuntimeMetricsQuery>(
              quotasTabRuntimeMetricsQuery,
              {},
              { signal },
            )
            if (!res.ok) return res
            return mapQuotasRuntimeMetrics(res.value.runtimeMetrics)
          },
          { ttlMs: 30_000, topics: ['runtime_metrics', 'model_metrics', 'telemetry'], reason },
        ),
        resourceCache.fetch<KeeperCostsPayload>(
          QUOTAS_KEEPER_COSTS_KEY,
          async (signal) => {
            const res = await fetchRelayQuery<QuotasTabKeeperCostsQuery>(
              quotasTabKeeperCostsQuery,
              { windowMinutes: 1440 },
              { signal },
            )
            if (!res.ok) return res
            return mapQuotasKeeperCosts(res.value.keeperCosts)
          },
          {
            ttlMs: 20_000,
            topics: ['keeper_costs', 'model_metrics', 'keeper_turn_complete', 'cost'],
            reason,
            retainOnRetryableError: true,
          },
        ),
        // The spend table is the OpenCode Go account's: read it when an
        // account reports that plan's usage window, and no other time. Each
        // read walks the days of the window, so it follows no cost event; it
        // is read again after its TTL, when the tab loads again.
        accountsLoad.then((accounts) =>
          accounts.kind === 'value' && accounts.data.provider_usage_windows.some(scopeReportsOpencodeGoUsage)
            ? resourceCache.fetch<KeeperGatewaySpendPayload>(
                QUOTAS_GATEWAY_SPEND_KEY,
                async (signal) => {
                  const res = await fetchRelayQuery<QuotasTabKeeperGatewaySpendQuery>(
                    quotasTabKeeperGatewaySpendQuery,
                    { days: GATEWAY_SPEND_WINDOW_DAYS },
                    { signal },
                  )
                  if (!res.ok) return res
                  return mapQuotasKeeperGatewaySpend(res.value.keeperGatewaySpend)
                },
                { ttlMs: GATEWAY_SPEND_TTL_MS, reason, retainOnRetryableError: true },
              )
            : null,
        ),
      )
    }

    return Promise.all(jobs).then(() => {
      if (mountedRef.current && isEpochCurrent(startEpoch)) markViewSynced()
    })
  }

  useEffect(() => {
    void loadAll('mount')
  }, [providerDays, session.kind, epoch, canManagePersonal, canManageHost])

  useEffect(() => {
    // The runtime document follows its notice below.
    const watchedTopics = new Set([
      'runtime_metrics',
      'keeper_costs',
      'provider_usage',
      'provider_standing',
      'quota',
      'provider_accounts',
      'setup_inventory',
      'dataset_invalidation',
      ...RUNTIME_ACCOUNTS_TOPICS,
    ])
    let timer: ReturnType<typeof setTimeout> | null = null
    const scheduleRefresh = () => {
      if (timer !== null) clearTimeout(timer)
      timer = setTimeout(() => {
        timer = null
        if (!mountedRef.current || !isEpochCurrent(epoch)) return
        void loadAll('sse')
      }, 450)
    }
    const unsubFrames = subscribeObserverFrames((frame) => {
      if (extractObserverTopics(frame).some((topic) => watchedTopics.has(topic))) {
        scheduleRefresh()
      }
    })
    // A name this build does not have marks no cached answer, so the entry is marked here.
    // The stream's return reads everything again below.
    const stopFollowing = followReads(RUNTIME_RESOLVED_READS, (_due, cause) => {
      if (cause === 'maybe_behind') return
      resourceCache.invalidateKey(RUNTIME_RESOLVED_KEY)
      scheduleRefresh()
    })
    const recover = () => {
      if (!mountedRef.current || !isEpochCurrent(epoch)) return
      void loadAll('sse')
    }
    const unsubReconnect = subscribeObserverReconnect(recover)
    const unsubResync = subscribeObserverResync(recover)
    return () => {
      if (timer !== null) clearTimeout(timer)
      unsubFrames()
      stopFollowing()
      unsubReconnect()
      unsubResync()
    }
  }, [providerDays, session.kind, epoch, adminLocked])

  const resolvedData = resolvedObs.kind === 'value' ? resolvedObs.data : null
  useEffect(() => {
    if (resolvedData) setNowUnix(Date.now() / 1000)
  }, [resolvedData])

  // The tab's clock ticks every 30 seconds and its countdowns follow it. A
  // rest ends between two ticks, and at its end the server stops reporting
  // it, while the tab reads on mount and on the button only. So while
  // something rests the tab also looks at the clock a second after the next
  // end, and reads again once a rest is over.
  // A kept document whose re-read failed may hold a rest that has ended.
  // It sets no clock: reading again every 30 seconds while the server is
  // down helps no one. The button and the stream still read.
  const freshResolvedData = resolvedObs.kind === 'value' && resolvedObs.refreshError === undefined ? resolvedObs.data : null
  const restEnds = useMemo(
    () => (freshResolvedData?.runtimes ?? []).flatMap((rt) => (rt.quota_rest !== null ? [rt.quota_rest.until] : [])),
    [freshResolvedData],
  )
  const [clockLooks, setClockLooks] = useState(0)
  useEffect(() => {
    const delayMs = restClockDelayMs(restEnds, Date.now())
    if (delayMs === null) return undefined
    const timer = window.setTimeout(() => {
      setNowUnix(Date.now() / 1000)
      if (someRestIsOver(restEnds, Date.now())) void loadAll('manual')
      setClockLooks((looks) => looks + 1)
    }, delayMs)
    return () => window.clearTimeout(timer)
  }, [restEnds, clockLooks, providerDays, session.kind, epoch, adminLocked])
  const accountEmails = useMemo(
    () => new Map<string, SetupAccountEmail>(
      hostInventoryObs.kind === 'value' && Array.isArray(hostInventoryObs.data.account_emails)
        ? hostInventoryObs.data.account_emails.map((row) => [row.integration_id, row] as const)
        : [],
    ),
    [hostInventoryObs],
  )

  const historyData: ProviderUsageHistoryResponse | null =
    historyObs.kind === 'value' ? historyObs.data : null

  const accountsData = accountsObs.kind === 'value' ? accountsObs.data : null
  const enrichedScopes = useMemo(
    () => enrichQuotaScopes({
      scopes: accountsData?.provider_usage_windows ?? [],
      accountEmails,
      runtimes: resolvedData?.runtimes ?? [],
      lanes: resolvedData?.lanes ?? [],
      assignments: resolvedData?.assignments ?? [],
      history: historyData,
      nowUnix,
    }),
    [accountsData, resolvedData, accountEmails, historyData, nowUnix],
  )

  const historyAdminOnly = !canReadOperatorAccounts(session)

  const overview: QuotasOverviewProps = {
    resolved: resolvedRead(resolvedObs),
    accounts: accountsRead(accountsObs, resolvedObs, enrichedScopes, accountsAdminOnly),
    accountEmails,
    history: historyData,
    metrics: metricsRead(runtimeMetricsObs, canManageHost),
    keeperCosts: keeperCostsObs.kind === 'value' ? keeperCostsObs.data : null,
    keeperCostsError: keeperCostsObs.kind === 'failed' ? keeperCostsObs.error.message : null,
    gatewaySpend: {
      days: GATEWAY_SPEND_WINDOW_DAYS,
      payload: gatewaySpendObs.kind === 'value' ? gatewaySpendObs.data : null,
      error: gatewaySpendObs.kind === 'failed' ? gatewaySpendObs.error.message : null,
    },
    nowUnix,
    onInspect: props.onInspect,
  }
  const credentialsHref = credentialsPath(session)
  // Limits and usage read only what an Admin may read, so a member has the
  // now tab alone: no tab bar, and a link to limits or usage opens now, as an
  // unknown tab does.
  const views: readonly QuotasView[] = canManageHost ? QUOTAS_VIEWS : ['now']
  const requestedView = parseQuotasView(props.entityTab)
  const view: QuotasView = views.includes(requestedView) ? requestedView : 'now'
  const viewTabs = useManualTabs(view)
  // The reads each tab draws from. A member's accounts and run reads are
  // absent and give no time.
  const showGatewaySpend = overview.accounts.kind === 'ready'
    && overview.accounts.data.some(({ scope }) => scopeReportsOpencodeGoUsage(scope))
  const tabReads: Readonly<Record<QuotasView, readonly Observed<unknown>[]>> = {
    now: [resolvedObs, accountsObs, laneRunsObs],
    limits: showGatewaySpend ? [accountsObs, resolvedObs, gatewaySpendObs] : [accountsObs, resolvedObs],
    usage: [runtimeMetricsObs, keeperCostsObs, historyObs, accountsObs, resolvedObs],
  }
  const freshness = tabFreshness(tabReads[view])
  // The open runs are drawn on the now tab alone, which reads them on mount
  // and on the stream; the button reads them with the rest of that tab.
  const refresh = () => Promise.all([loadAll('manual'), view === 'now' ? loadRunningLaneRuns('manual') : null])
  // A section that failed with nothing kept says so in its own alert. A kept
  // value hides its failure, so the head is the only place that says it.
  const headIsAlert = freshness.kind === 'failed' && freshness.lastSuccessAtMs !== null

  return html`
    <div className="ov" data-testid="runtime-quotas-tab">
      <header className="ov-head">
        <div>
          <h1>${resolveCopy(NAV_L2_SEGMENT_COPY.quotas)}</h1>
          <p
            className=${freshness.kind === 'failed' ? 'ov-sub qo-note-failed' : 'ov-sub'}
            role=${headIsAlert ? 'alert' : undefined}
            data-testid="quotas-freshness"
          >
            ${freshnessText(freshness, nowUnix)}
          </p>
        </div>
        <div style=${{ display: 'flex', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
          <${RefreshButton} onRefresh=${refresh} />
        </div>
      </header>

      ${views.length > 1 && html`
        <div className="ap-viewseg" ...${viewTabs.list} aria-label="Quotas 탭" style=${{ alignSelf: 'flex-start' }}>
          ${views.map((id) => html`
            <button
              key=${id}
              type="button"
              ...${viewTabs.tab(id)}
              className=${`ap-viewbtn ${view === id ? 'on' : ''}`}
              data-testid=${`quotas-tab-${id}`}
              onClick=${() => props.onNavigate(quotasPath(id))}
            >
              ${QUOTAS_VIEW_LABEL[id]}
            </button>
          `)}
        </div>
      `}

      ${resolvedObs.kind === 'failed' && html`
        <div className="ap-error" role="alert">할당량 요약 조회 실패: ${resolvedObs.error.message}</div>
      `}

      <div className="ap-tab-body" ...${views.length > 1 ? viewTabs.panel : {}}>
      ${view === 'now' && html`
        <${QuotasNowView}
          overview=${overview}
          canManageHost=${!adminLocked}
          onNavigate=${props.onNavigate}
        />
      `}
      ${view === 'limits' && html`
        <${QuotasLimitsView}
          overview=${overview}
          enrichedScopes=${enrichedScopes}
          hive=${hiveObs}
          nowUnix=${nowUnix}
          canManageProviders=${canManageProviders}
          adminLocked=${adminLocked}
          credentialsHref=${credentialsHref}
          onInspect=${props.onInspect}
          onNavigate=${props.onNavigate}
        />
      `}
      ${view === 'usage' && html`
        <${QuotasUsageView}
          overview=${overview}
          historyObs=${historyObs}
          historyAdminOnly=${historyAdminOnly}
          canManagePersonal=${canManagePersonal}
          providerDays=${providerDays}
        />
      `}
      </div>
    </div>
  `
}
