/**
 * Runtime L1 Tab 1: Quotas & Rate Limits
 *
 * - The overview (quotas-overview.ts) leads with how many runtimes can answer
 *   now, what each gating window has left, the last 24 hours of tokens
 *   (/api/v1/runtime/metrics) and the requests running now. Paths, credential
 *   sources, window burn / cutoff timing and remediation live in the account
 *   drawer that a click on an account opens.
 * - Operator accounts (GET /api/v1/runtime/accounts) and their usage history
 *   (GET /api/v1/dashboard/provider-usage-history?days=<timeWindowProviderDays>,
 *   strictly 1|7|14, HTTP 200 { state: "unavailable", reason } per #36) are
 *   Admin reads (operator-accounts-read.ts). Any other session sees one line
 *   in their place.
 * - Keys and CLI logins are not managed here: a member's own in Account →
 *   제공자 계정, the host's in Settings → 제공자 (credentialsPath).
 */

import { html } from '../../lib/html'
import { useEffect, useMemo, useRef, useState } from 'react'
import type uPlot from 'uplot'
import {
  apiGet,
  authSession,
  canAccessAdmin,
  canAccessMemberWorkspace,
  currentSessionEpoch,
  extractObserverTopics,
  formatObserved,
  isEpochCurrent,
  markViewSynced,
  resourceCache,
  RETAINED_VALUE_NOTE,
  sessionEpoch,
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
  timeWindow,
  timeWindowProviderDays,
  type AuthSession,
  type Observed,
} from '../../core'
import { isUtilizationSpent } from '../../lib/quota-window'
import {
  PopoverMenu,
  RefreshButton,
  UPlotChart,
  type PopoverMenuItem,
  type UPlotSeriesSpec,
} from '../../components/primitives'
import {
  causeBadgeStyle,
  formatReleaseSummary,
  groupRestingRuntimes,
  quotaRestCauseMeta,
  restClockDelayMs,
  someRestIsOver,
  soonestReleaseWords,
  type QuotaRestCauseFilter,
  type QuotaRestSortKey,
} from './quota-rest-groups'
import { RuntimeLivenessPanel } from './runtime-liveness-panel'
import { loadSetupInventory, SETUP_INVENTORY_KEY } from './setup-inventory-read'
import {
  canReadOperatorAccounts,
  loadProviderUsageHistory,
  loadRuntimeAccounts,
  readProviderUsageHistory,
  readRuntimeAccounts,
  RUNTIME_ACCOUNTS_TOPICS,
} from './operator-accounts-read'
import {
  apiUnreportedBadgeLabel,
  apiUnreportedDescription,
  decodeRuntimeMetrics24h,
  enrichQuotaScopes,
  formatDurationKo,
  runtimeBlockReason,
  unusableReasonLabel,
  utilizationToPct,
  type EnrichedQuotaScope,
  type RuntimeMetrics24hSnapshot,
} from './quota-scope-view'
import { QuotasOverview } from './quotas-overview'
import type { OverviewRead } from './quotas-overview-parts'
import {
  decodeKeeperCostsPayload,
  decodeMultiAccountIntegrations,
  formatCreditBalance,
  formatResetCountdown,
  formatUnixTime,
  formatUsd,
  loadRuntimeResolved,
  resolveRuntimeMediaCapabilities,
  quotaRestSummary,
  type KeeperCostsPayload,
  type MultiAccountIntegration,
  type MultiAccountIntegrationsResponse,
  type ProviderUsageHistoryPoint,
  type ProviderUsageHistoryResponse,
  type RuntimeAccountsPayload,
  type RuntimeQuotaRest,
  type RuntimeResolvedPayload,
  type SetupAccountEmail,
  type SetupIntegration,
  type SetupInventoryPayload,
  type WorkspaceViewProps,
} from './types'
import { ROUTE } from '../../routes/paths'
import { INTEGRATIONS_KEY } from '../account/provider-accounts-read'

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

/** Where this session manages provider credentials: an Admin the host's keys
 *  in Settings, a member their own in Account. */
function credentialsPath(session: AuthSession): string {
  return canAccessAdmin(session) ? `${ROUTE.settings}?section=providers` : ROUTE.accountProviders
}

function scopeBadgeSpec(item: EnrichedQuotaScope): {
  readonly label: string
  readonly style: { readonly background: string; readonly border: string; readonly color: string }
} {
  if (item.usability.kind === 'unusable') {
    const label =
      item.usability.reason === 'exhausted_resting' && item.classification.kind === 'exhausted_zero'
        ? item.classification.badge
        : unusableReasonLabel(item.usability.reason)
    const isMuted =
      item.usability.reason === 'missing_credential' || item.usability.reason === 'unconfigured'
    return {
      label,
      style: isMuted
        ? { background: 'var(--idle-soft)', border: '1px solid var(--idle-border)', color: 'var(--fg-3)' }
        : { background: 'var(--err-soft)', border: '1px solid var(--err-border)', color: 'var(--err-fg)' },
    }
  }
  switch (item.classification.kind) {
    case 'amount':
      return {
        label: item.classification.badge,
        style: { background: 'var(--info-soft)', border: '1px solid var(--info-border)', color: 'var(--info-fg)' },
      }
    case 'overage':
      return {
        label: item.classification.badge,
        style: { background: 'var(--brass-soft)', border: '1px solid var(--brass-border)', color: 'var(--brass-1)' },
      }
    case 'subscription_zero':
      return {
        label: item.classification.badge,
        style: item.maxPct !== null && item.maxPct >= 90
          ? { background: 'var(--warn-soft)', border: '1px solid var(--warn-border)', color: 'var(--warn-fg)' }
          : { background: 'var(--ok-soft)', border: '1px solid var(--ok-border)', color: 'var(--ok-fg)' },
      }
    case 'exhausted_zero':
      return {
        label: item.classification.badge,
        style: { background: 'var(--err-soft)', border: '1px solid var(--err-border)', color: 'var(--err-fg)' },
      }
    case 'spend':
      return {
        label: item.classification.badge,
        style: { background: 'var(--bg-2)', border: '1px solid var(--line-2)', color: 'var(--fg-2)' },
      }
    case 'unreported':
      if (item.apiUnreportedKind !== null) {
        return {
          label: apiUnreportedBadgeLabel(item.apiUnreportedKind),
          style: item.apiUnreportedKind === 'local_runtime'
            ? { background: 'var(--ok-soft)', border: '1px solid var(--ok-border)', color: 'var(--ok-fg)' }
            : { background: 'var(--bg-2)', border: '1px solid var(--line-2)', color: 'var(--fg-2)' },
        }
      }
      return {
        label: item.classification.badge,
        style: { background: 'var(--idle-soft)', border: '1px solid var(--idle-border)', color: 'var(--fg-3)' },
      }
  }
}

function historyPointValueLabel(pt: ProviderUsageHistoryPoint): string {
  const u = pt.utilization
  switch (u.unit) {
    case 'fraction':
      return `${Math.min(100, Math.max(0, u.value * 100)).toFixed(1)}%`
    case 'percent':
      return `${Math.min(100, Math.max(0, u.value)).toFixed(0)}%`
    case 'usd':
      return u.limit !== null ? `${formatUsd(u.value)} / ${formatUsd(u.limit)}` : formatUsd(u.value)
    case 'credit_balance':
      return formatCreditBalance(u.remaining, u.total, u.currency)
    case 'credit_unlimited':
      return '무제한 크레딧'
    case 'credit_overage':
      return u.in_use ? '추가 크레딧 사용 중' : '추가 크레딧 활성'
  }
}

const KNOWN_CAUSE_FILTERS: readonly RuntimeQuotaRest['cause'][] = [
  'payment_refused',
  'provider_quota_refused',
  'usage_read',
]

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
      return { kind: 'unread', text: '런타임 목록을 읽지 못했어요.' }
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
  const win = timeWindow.value
  const providerDays = timeWindowProviderDays(win)
  const session = authSession.value
  const epoch = sessionEpoch.value
  const canManagePersonal = canAccessMemberWorkspace(session)
  const canManageHost = canAccessAdmin(session)
  const adminLocked = !canManageHost
  const canManageProviders = canManagePersonal

  const resolvedObs = resourceCache.observe<RuntimeResolvedPayload>('runtime:resolved').value
  const accountsObs = readRuntimeAccounts()
  // Only a session that is not Admin sees who may read the accounts. A 403 to
  // an Admin session is a failed read; the role re-check it starts moves a
  // session that lost Admin to a new epoch, which lands here.
  const accountsAdminOnly = !canReadOperatorAccounts(session)
  const historyObs = readProviderUsageHistory(providerDays)
  const runtimeMetricsObs = resourceCache.observe<RuntimeMetrics24hSnapshot>('runtime:metrics:24h').value
  const keeperCostsObs = resourceCache.observe<KeeperCostsPayload>('runtime:keeper-costs:24h').value
  const hostInventoryObs = resourceCache.observe<SetupInventoryPayload>(SETUP_INVENTORY_KEY).value
  const personIntegObs = resourceCache.observe<MultiAccountIntegrationsResponse>(INTEGRATIONS_KEY).value

  const [pausedPanelPref, setPausedPanelPref] = useState<boolean | null>(null)
  const [pausedSortBy, setPausedSortBy] = useState<QuotaRestSortKey>('release')
  const [pausedCauseFilter, setPausedCauseFilter] = useState<QuotaRestCauseFilter>('all')
  const [expandedGroups, setExpandedGroups] = useState<ReadonlySet<string>>(() => new Set())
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
        'runtime:resolved',
        loadRuntimeResolved,
        {
          ttlMs: 15_000,
          // A usage report moves the accounts, not the runtime document.
          topics: ['runtime', 'runtime_resolved', 'provider_standing', 'quota', 'config'],
          reason,
        },
      ),
      resourceCache.fetch<MultiAccountIntegrationsResponse>(
        INTEGRATIONS_KEY,
        (signal) => apiGet<MultiAccountIntegrationsResponse>('/api/v1/auth/integrations', {
          signal,
          decode: decodeMultiAccountIntegrations,
        }),
        { ttlMs: 30_000, topics: ['provider_accounts', 'config'], reason },
      ),
    ]

    if (canAccessAdmin(curSession)) {
      jobs.push(
        loadRuntimeAccounts(reason),
        loadProviderUsageHistory(providerDays, reason),
        loadSetupInventory(reason),
        resourceCache.fetch<RuntimeMetrics24hSnapshot>(
          'runtime:metrics:24h',
          (signal) => apiGet<RuntimeMetrics24hSnapshot>('/api/v1/runtime/metrics', {
            signal,
            decode: decodeRuntimeMetrics24h,
          }),
          { ttlMs: 30_000, topics: ['runtime_metrics', 'model_metrics', 'telemetry'], reason },
        ),
        resourceCache.fetch<KeeperCostsPayload>(
          'runtime:keeper-costs:24h',
          (signal) => apiGet<KeeperCostsPayload>('/api/v1/dashboard/keeper-costs?window=1440', {
            signal,
            decode: decodeKeeperCostsPayload,
          }),
          {
            ttlMs: 20_000,
            topics: ['keeper_costs', 'model_metrics', 'keeper_turn_complete', 'cost'],
            reason,
            retainOnRetryableError: true,
          },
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
    const watchedTopics = new Set([
      'runtime',
      'runtime_resolved',
      'runtime_metrics',
      'keeper_costs',
      'provider_usage',
      'provider_standing',
      'quota',
      'config',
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
    const recover = () => {
      if (!mountedRef.current || !isEpochCurrent(epoch)) return
      void loadAll('sse')
    }
    const unsubReconnect = subscribeObserverReconnect(recover)
    const unsubResync = subscribeObserverResync(recover)
    return () => {
      if (timer !== null) clearTimeout(timer)
      unsubFrames()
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
  const restEnds = useMemo(
    () => (resolvedData?.runtimes ?? []).flatMap((rt) => (rt.quota_rest !== null ? [rt.quota_rest.until] : [])),
    [resolvedData],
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

  const integrations: readonly SetupIntegration[] = useMemo(
    () => (hostInventoryObs.kind === 'value' && Array.isArray(hostInventoryObs.data.integrations)
      ? hostInventoryObs.data.integrations
      : []),
    [hostInventoryObs],
  )

  const historyAdminOnly = !canReadOperatorAccounts(session)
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

  const personIntegrations: readonly MultiAccountIntegration[] = useMemo(
    () => (personIntegObs.kind === 'value' && Array.isArray(personIntegObs.data.integrations)
      ? personIntegObs.data.integrations
      : []),
    [personIntegObs],
  )

  const providerDisplayNames = useMemo(() => {
    const names = new Map<string, string>()
    for (const integ of personIntegrations) {
      if (integ.integration_id && integ.display_name) {
        names.set(integ.integration_id, integ.display_name)
      }
    }
    for (const integ of integrations) {
      if (integ.id && integ.display_name) {
        names.set(integ.id, integ.display_name)
      }
    }
    for (const scope of accountsData?.provider_usage_windows ?? []) {
      for (const p of scope.providers) {
        if (p.id && p.display_name) {
          names.set(p.id, p.display_name)
        }
      }
    }
    return names
  }, [accountsData, integrations, personIntegrations])

  const basePausedGrouped = useMemo(
    () => groupRestingRuntimes(resolvedData?.runtimes ?? [], {
      providerDisplayNames,
      accountEmails,
      sortBy: pausedSortBy,
      causeFilter: 'all',
    }),
    [resolvedData, providerDisplayNames, accountEmails, pausedSortBy],
  )

  const effectiveCauseFilter: QuotaRestCauseFilter =
    pausedCauseFilter !== 'all' && (basePausedGrouped.summary.causeCounts[pausedCauseFilter] ?? 0) > 0
      ? pausedCauseFilter
      : 'all'

  const pausedGrouped = useMemo(
    () => (effectiveCauseFilter === 'all'
      ? basePausedGrouped
      : groupRestingRuntimes(resolvedData?.runtimes ?? [], {
          providerDisplayNames,
          accountEmails,
          sortBy: pausedSortBy,
          causeFilter: effectiveCauseFilter,
        })),
    [basePausedGrouped, effectiveCauseFilter, resolvedData, providerDisplayNames, accountEmails, pausedSortBy],
  )

  const togglePausedGroup = (provider: string) => {
    setExpandedGroups((prev) => {
      const next = new Set(prev)
      if (next.has(provider)) next.delete(provider)
      else next.add(provider)
      return next
    })
  }

  const openScopeDetail = (item: EnrichedQuotaScope) => {
    const { scope, classification, windowBurns, history, impact, scopeRuntimes } = item
    const badge = scopeBadgeSpec(item)
    const pid = item.primaryProviderId
    // A resting account says so, in the words the paused panel uses for the
    // cause. A rest that is over on this page's clock is one the panel calls
    // released until the next read drops it, so it is not called paused here.
    const restSummary = quotaRestSummary(scopeRuntimes, nowUnix)
    const restMeta = restSummary !== null ? quotaRestCauseMeta(restSummary.rest.cause) : null
    const partialRestSuffix =
      restSummary !== null && restSummary.totalCount > 1 && restSummary.restingCount < restSummary.totalCount
        ? ` (${restSummary.restingCount}/${restSummary.totalCount})`
        : ''
    const capabilities = scopeRuntimes.map(resolveRuntimeMediaCapabilities)
    const scopeVision = capabilities.some((caps) => caps.visionInput)
    const scopeImageGen = capabilities.some((caps) => caps.imageOutput)

    props.onInspect({
      title: `할당량 상세 · ${item.displayName}`,
      subtitle: `${item.credentialSourceLabel} · ${badge.label}`,
      kind: 'quota_scope_detail',
      data: {
        scope: scope.scope,
        scope_id: scope.scope_id,
        credential_source: scope.credential_source,
        usability: item.usability,
        classification,
        creditHighlights: item.creditHighlights,
        windowBurns,
        history,
        impact,
      },
      render: () => html`
        <div data-testid="quota-scope-detail" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-3)' }}>
          <section className="wka-card" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
            <div style=${{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
              <div>
                <div style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-1)', flexWrap: 'wrap', fontWeight: 600, fontSize: 'var(--fs-14)', color: 'var(--fg-1)' }}>
                  <span>${item.displayName}</span>
                  ${scopeVision && html`<span className="mono rt-cap-chip" data-testid=${`scope-${pid}-cap-vision`}>Vision</span>`}
                  ${scopeImageGen && html`<span className="mono rt-cap-chip rt-cap-chip--gen" data-testid=${`scope-${pid}-cap-image-gen`}>Image Gen</span>`}
                </div>
                <div className="mono" data-testid="quota-detail-credential-source" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>${item.credentialSourceLabel}</div>
              </div>
              <span
                className="mono tnum"
                style=${{
                  ...badge.style,
                  padding: 'var(--sp-0) var(--sp-2)',
                  borderRadius: 'var(--radius-pill)',
                  fontSize: 'var(--fs-11)',
                  fontWeight: 600,
                }}
              >
                ${badge.label}
              </span>
            </div>
            ${item.creditBalances.length > 0 && html`
              <div className="mono tnum" style=${{ fontSize: 'var(--fs-12)', color: 'var(--info-fg)', fontWeight: 600 }}>
                잔액: ${item.creditBalances.map((b) => b.label).join(' · ')}
              </div>
            `}
            ${item.creditFlags.length > 0 && html`
              <div className="mono" style=${{ fontSize: 'var(--fs-12)', color: 'var(--ok-fg)', fontWeight: 600 }}>
                ${item.creditFlags.join(' · ')}
              </div>
            `}
            ${item.apiUnreportedKind !== null && html`
              <div style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>
                ${apiUnreportedDescription(item.apiUnreportedKind)}
              </div>
            `}
            ${item.accountLines.length > 0 && html`
              <div style=${{ display: 'flex', flexDirection: 'column', gap: '2px' }}>
                ${item.accountLines.map((line, index) => html`
                  <div key=${index} className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>${line}</div>
                `)}
              </div>
            `}
            ${restMeta !== null && html`
              <div data-testid="quota-detail-rest" style=${{ fontSize: 'var(--fs-11)', color: causeBadgeStyle(restMeta.tone).color }}>
                일시 중지${partialRestSuffix} · ${restMeta.shortLabel}
              </div>
            `}
            ${canManageProviders && html`
              <div data-testid="quota-detail-actions" style=${{ display: 'flex', gap: 'var(--sp-1)', flexWrap: 'wrap' }}>
                <button
                  type="button"
                  className="btn-ghost"
                  onClick=${() => props.onNavigate(credentialsPath(session))}
                >
                  자격 증명 관리
                </button>
                ${!adminLocked && html`
                  <button
                    type="button"
                    className="btn-ghost"
                    onClick=${() => props.onNavigate(`${ROUTE.settings}?key=providers.${encodeURIComponent(pid)}`)}
                  >
                    Open Config Key
                  </button>
                `}
              </div>
            `}
            ${scopeRuntimes.some((rt) => runtimeBlockReason(rt, nowUnix) !== null) && html`
              <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', paddingTop: 'var(--sp-1)', borderTop: '1px solid var(--line-1)' }}>
                <div style=${{ fontSize: 'var(--fs-11)', fontWeight: 600, color: 'var(--err-fg)' }}>현재 휴식·제한 런타임</div>
                ${scopeRuntimes.filter((rt) => runtimeBlockReason(rt, nowUnix) !== null).map((rt) => {
                  const reason = runtimeBlockReason(rt, nowUnix)
                  const activeRest = rt.quota_rest !== null && rt.quota_rest.until > nowUnix ? rt.quota_rest : null
                  const rel = activeRest ? formatReleaseSummary(activeRest.until, activeRest.reset_stated, nowUnix) : null
                  const statusText = reason === 'credential_refused'
                    ? '인증 거부 (401/403)'
                    : activeRest !== null
                      ? `${quotaRestCauseMeta(activeRest.cause).shortLabel} · ${rel?.countdown ?? '미정'}${rel?.localTime ? ` (${rel.localTime})` : ''}`
                      : '429 속도 제한'
                  return html`
                    <div key=${rt.id} className="mono tnum" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)', display: 'flex', justifyContent: 'space-between', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
                      <span>${rt.id}</span>
                      <span>${statusText}</span>
                    </div>
                  `
                })}
              </div>
            `}
          </section>

          <section className="wka-card" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
            <h4 style=${{ margin: 0, fontSize: 'var(--fs-13)', color: 'var(--fg-1)' }}>창별 잔액 · 소진 · 지속 시간 분석</h4>
            ${windowBurns.length === 0
              ? html`<div className="dtable-absent">${item.apiUnreportedKind !== null ? apiUnreportedDescription(item.apiUnreportedKind) : '보고된 할당량 창이 없습니다.'}</div>`
              : html`
                  <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
                    ${windowBurns.map((burn, bIdx) => {
                      const rawWindow = scope.windows[bIdx]
                      const u = rawWindow?.utilization
                      const auxTag =
                        burn.role === 'counts_other_use'
                        && (u?.unit === 'fraction' || u?.unit === 'percent')
                          ? ' (보조)'
                          : ''
                      const valueText = u?.unit === 'credit_balance'
                        ? formatCreditBalance(u.remaining, u.total, u.currency)
                        : u?.unit === 'credit_unlimited'
                          ? '무제한 크레딧'
                          : u?.unit === 'credit_overage'
                            ? (u.in_use ? '추가 크레딧 사용 중' : '추가 크레딧 활성')
                            : u?.unit === 'usd'
                              ? (u.limit !== null ? `${formatUsd(u.value)} / ${formatUsd(u.limit)}` : `${formatUsd(u.value)} 사용`)
                              : (burn.utilizationPct !== null ? `${burn.utilizationPct.toFixed(1)}%` : '미보고')
                      const resetText = burn.resetsAtSec !== null
                        ? ` · 리셋 ${formatResetCountdown(burn.resetsAtSec, nowUnix)}`
                        : ''
                      return html`
                        <div
                          key=${`${burn.label}-${burn.limitId ?? bIdx}`}
                          style=${{
                            padding: 'var(--sp-2)',
                            borderRadius: 'var(--radius-sm)',
                            background: 'var(--bg-2)',
                            border: `1px solid ${burn.spent ? 'var(--err-border)' : 'var(--line-1)'}`,
                            display: 'flex',
                            flexDirection: 'column',
                            gap: '4px',
                          }}
                        >
                          <div style=${{ display: 'flex', justifyContent: 'space-between', gap: 'var(--sp-2)', flexWrap: 'wrap', fontSize: 'var(--fs-12)' }}>
                            <span className="mono" style=${{ fontWeight: 600 }}>
                              ${burn.label}${burn.limitId ? ` (${burn.limitId})` : ''}${auxTag}
                            </span>
                            <span className="mono tnum" style=${{ color: burn.spent ? 'var(--err-fg)' : 'var(--fg-2)', fontWeight: 600 }}>
                              ${valueText}${resetText}
                            </span>
                          </div>
                          ${burn.spent && burn.elapsedSinceStartSec !== null
                            ? html`
                                <div className="mono tnum" style=${{ fontSize: 'var(--fs-12)', color: 'var(--err-fg)', fontWeight: 600 }}>
                                  ⏱ 창 시작 후 ${formatDurationKo(burn.elapsedSinceStartSec)} 시점에 마지막 소진 관측
                                </div>
                              `
                            : burn.elapsedSinceStartSec !== null
                              ? html`
                                  <div className="mono tnum" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>
                                    창 경과 ${formatDurationKo(burn.elapsedSinceStartSec)}${burn.projectedTotalSec !== null
                                      ? ` · 현재 페이스 기준 약 ${formatDurationKo(burn.projectedTotalSec)} 지속 예상`
                                      : ''}
                                  </div>
                                `
                              : (u?.unit === 'credit_balance' || u?.unit === 'credit_unlimited' || u?.unit === 'credit_overage')
                                ? null
                                : html`
                                    <div className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
                                      창 길이 또는 리셋 시각 미보고 — 소진 경과 계산 불가
                                    </div>
                                  `}
                          <div className="mono tnum" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)', display: 'flex', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
                            ${burn.windowStartSec !== null && html`<span>추정 시작 ${formatUnixTime(burn.windowStartSec)}</span>`}
                            <span>마지막 관측 ${formatUnixTime(burn.observedAtSec)}</span>
                            <span>출처 ${burn.source}</span>
                          </div>
                        </div>
                      `
                    })}
                    <div style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
                      ※ 소진 경과는 창 추정 시작 시각(리셋 시각 − 창 길이)부터 마지막 소진 관측 시각 기준입니다.
                    </div>
                  </div>
                `}
          </section>

          <section className="wka-card" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
            <h4 style=${{ margin: 0, fontSize: 'var(--fs-13)', color: 'var(--fg-1)' }}>
              최근 이력 통계${history ? ` (${history.days}일)` : ''}
            </h4>
            ${history === null || history.points.length === 0
              ? html`<div className="dtable-absent">선택 기간 내 이 스코프의 저장된 사용량 이력이 없습니다.</div>`
              : html`
                  <div className="mono tnum" style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-2)', display: 'flex', gap: 'var(--sp-3)', flexWrap: 'wrap' }}>
                    <span>관측 일수 ${history.observedDays}일</span>
                    <span style=${{ color: history.exhaustedDays > 0 ? 'var(--err-fg)' : 'var(--ok-fg)', fontWeight: 600 }}>
                      소진 일수 ${history.exhaustedDays}일
                    </span>
                    ${history.peakPct !== null && html`<span>최고 사용률 ${history.peakPct.toFixed(1)}%</span>`}
                  </div>
                  <div style=${{ overflowX: 'auto' }}>
                    <table className="dtable" style=${{ width: '100%', fontSize: 'var(--fs-11)' }}>
                      <thead>
                        <tr>
                          <th>관측 시각</th>
                          <th>창</th>
                          <th>사용량</th>
                          <th>리셋</th>
                        </tr>
                      </thead>
                      <tbody>
                        ${history.points.slice(0, 14).map((pt, pIdx) => {
                          const ptPct = utilizationToPct(pt.utilization)
                          return html`
                            <tr key=${`${pt.observed_at}-${pt.kind}-${pt.limit_id ?? pIdx}`}>
                              <td className="mono tnum">${formatUnixTime(pt.observed_at)}</td>
                              <td className="mono">${pt.kind}${pt.limit_id ? ` (${pt.limit_id})` : ''}</td>
                              <td className="mono tnum" style=${{ color: ptPct !== null && ptPct >= 100 ? 'var(--err-fg)' : 'var(--fg-1)' }}>
                                ${historyPointValueLabel(pt)}
                              </td>
                              <td className="mono tnum">${pt.resets_at ? formatUnixTime(pt.resets_at) : '—'}</td>
                            </tr>
                          `
                        })}
                      </tbody>
                    </table>
                  </div>
                `}
          </section>

          <section className="wka-card" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
            <h4 style=${{ margin: 0, fontSize: 'var(--fs-13)', color: 'var(--fg-1)' }}>이 계정을 쓰는 런타임 · 레인 · Keeper</h4>
            <div style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-2)', display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}>
              <div>
                <span style=${{ color: 'var(--fg-3)' }}>런타임 (${impact.runtimeIds.length}): </span>
                <span className="mono">${impact.runtimeIds.length > 0 ? impact.runtimeIds.join(', ') : '없음'}</span>
              </div>
              <div>
                <span style=${{ color: 'var(--fg-3)' }}>레인 (${impact.laneIds.length}): </span>
                <span className="mono">${impact.laneIds.length > 0 ? impact.laneIds.join(', ') : '없음'}</span>
              </div>
              <div>
                <span style=${{ color: 'var(--fg-3)' }}>Keeper (${impact.keepers.length}): </span>
                <span className="mono">${impact.keepers.length > 0 ? impact.keepers.join(', ') : '직접 연결 없음'}</span>
              </div>
            </div>
          </section>
        </div>
      `,
    })
  }

  const overviewAccounts = accountsRead(accountsObs, resolvedObs, enrichedScopes, accountsAdminOnly)
  // The accounts read keeps its last answer through a passing error; the
  // section says that answer is old and why.
  const accountsRefreshError = accountsObs.kind === 'value' ? accountsObs.refreshError : undefined
  const pausedSummary = pausedGrouped.summary
  const pausedGroups = pausedGrouped.groups
  const presentCauses = KNOWN_CAUSE_FILTERS.filter((c) => (pausedSummary.causeCounts[c] ?? 0) > 0)
  const allVisibleExpanded = pausedGroups.length > 0 && pausedGroups.every((g) => expandedGroups.has(g.provider))
  const pausedPanelOpen = pausedPanelPref ?? pausedSummary.hasPaymentRefused
  const globalSoonestRelease = pausedSummary.soonestUntil !== null
    ? formatReleaseSummary(pausedSummary.soonestUntil, pausedSummary.soonestResetStated, nowUnix)
    : null
  const sortLabelMap: Readonly<Record<QuotaRestSortKey, string>> = {
    release: '해제 임박순',
    count: '런타임 많은순',
    name: '이름순',
  }
  const activeFilterSuffix = effectiveCauseFilter !== 'all'
    ? ` · ${quotaRestCauseMeta(effectiveCauseFilter).shortLabel}`
    : pausedSortBy !== 'release'
      ? ` · ${sortLabelMap[pausedSortBy]}`
      : ''
  const pausedControlItems: readonly PopoverMenuItem[] = [
    {
      id: 'sort-release',
      label: '정렬: 해제 임박순',
      active: pausedSortBy === 'release',
      testId: 'paused-sort-release',
      onSelect: () => setPausedSortBy('release'),
    },
    {
      id: 'sort-count',
      label: '정렬: 런타임 많은순',
      active: pausedSortBy === 'count',
      testId: 'paused-sort-count',
      onSelect: () => setPausedSortBy('count'),
    },
    {
      id: 'sort-name',
      label: '정렬: 이름순',
      active: pausedSortBy === 'name',
      testId: 'paused-sort-name',
      onSelect: () => setPausedSortBy('name'),
    },
    ...(presentCauses.length >= 2
      ? [
          {
            id: 'filter-all',
            label: `사유: 전체 (${pausedSummary.restingCount})`,
            active: effectiveCauseFilter === 'all',
            testId: 'paused-filter-all',
            separatorBefore: true,
            onSelect: () => setPausedCauseFilter('all'),
          },
          ...presentCauses.map((cause) => {
            const meta = quotaRestCauseMeta(cause)
            const count = pausedSummary.causeCounts[cause] ?? 0
            return {
              id: `filter-${cause}`,
              label: `사유: ${meta.shortLabel} (${count})`,
              active: effectiveCauseFilter === cause,
              testId: `paused-filter-${cause}`,
              onSelect: () => setPausedCauseFilter(cause),
            }
          }),
        ]
      : []),
    {
      id: 'toggle-expand-all',
      label: allVisibleExpanded ? '모두 접기' : '모두 펼치기',
      testId: 'paused-expand-all-toggle',
      separatorBefore: true,
      onSelect: () => {
        if (allVisibleExpanded) {
          setExpandedGroups(new Set())
        } else {
          setExpandedGroups(new Set(pausedGroups.map((g) => g.provider)))
        }
      },
    },
  ]

  return html`
    <div className="ov" data-testid="runtime-quotas-tab">
      <header className="ov-head">
        <div>
          <span className="ov-eyebrow">5 RUNTIME · USAGE & BALANCES</span>
          <h1>런타임 사용량 및 한도</h1>
          <p className="ov-sub">
            사용 가능 런타임 · 잔여 크레딧 · 조회 창 ${win} (${providerDays}d)
          </p>
        </div>
        <div style=${{ display: 'flex', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
          <${RefreshButton} onRefresh=${() => loadAll('manual')} />
        </div>
      </header>

      ${resolvedObs.kind === 'failed' && html`
        <div className="ap-error" role="alert">할당량 요약 조회 실패: ${resolvedObs.error.message}</div>
      `}

      <${QuotasOverview}
        resolved=${resolvedRead(resolvedObs)}
        accounts=${overviewAccounts}
        accountsRefreshNote=${accountsRefreshError !== undefined ? `${RETAINED_VALUE_NOTE}: ${accountsRefreshError.message}` : null}
        accountEmails=${accountEmails}
        history=${historyData}
        metrics=${metricsRead(runtimeMetricsObs, canManageHost)}
        keeperCosts=${keeperCostsObs.kind === 'value' ? keeperCostsObs.data : null}
        keeperCostsError=${keeperCostsObs.kind === 'failed' ? keeperCostsObs.error.message : null}
        nowUnix=${nowUnix}
        onInspect=${props.onInspect}
        onOpenAccount=${(scopeId: string) => {
          const item = enrichedScopes.find((scope) => scope.key === scopeId)
          if (item !== undefined) openScopeDetail(item)
        }}
      />

      ${pausedSummary.restingCount > 0 && html`
        <section
          className="wka-card"
          data-testid="paused-runtimes-panel"
          aria-label="일시 중지 런타임"
          style=${{
            display: 'flex',
            flexDirection: 'column',
            gap: 'var(--sp-2)',
            borderColor: pausedSummary.hasPaymentRefused ? 'var(--err-border)' : 'var(--warn-border)',
            background: pausedSummary.hasPaymentRefused ? 'var(--err-soft)' : 'var(--warn-soft)',
          }}
        >
          <div style=${{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
            <button
              type="button"
              className="ap-disclosure-trigger"
              data-testid="paused-panel-toggle"
              aria-expanded=${pausedPanelOpen}
              onClick=${() => setPausedPanelPref(!pausedPanelOpen)}
              style=${{
                flex: '1 1 240px',
                padding: 'var(--sp-1) var(--sp-2)',
                color: 'var(--fg-1)',
              }}
            >
              <span style=${{ display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap', fontSize: 'var(--fs-13)', fontWeight: 600 }}>
                <span aria-hidden="true">${pausedPanelOpen ? '▾' : '▸'}</span>
                ${pausedPanelOpen
                  ? html`
                      <span>일시 중지 런타임 (${pausedSummary.restingCount}/${pausedSummary.totalRegistered})</span>
                      <span className="mono tnum" style=${{ fontSize: 'var(--fs-11)', fontWeight: 500, color: 'var(--fg-2)' }}>
                        ${pausedSummary.groupCount}개 계정
                      </span>
                    `
                  : html`
                      <span className="mono tnum" style=${{ fontSize: 'var(--fs-12)' }}>
                        일시 중지 ${pausedSummary.restingCount}/${pausedSummary.totalRegistered} (${pausedSummary.groupCount}개 계정)${globalSoonestRelease ? ` · ${soonestReleaseWords(globalSoonestRelease)}` : ''}
                      </span>
                    `}
              </span>
            </button>

            ${pausedPanelOpen && html`
              <div style=${{ display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap', flexShrink: 0 }}>
                ${globalSoonestRelease && html`
                  <span className="mono tnum" style=${{ fontSize: 'var(--fs-11)', color: globalSoonestRelease.isSoon ? 'var(--ok-fg)' : 'var(--fg-2)' }}>
                    ${soonestReleaseWords(globalSoonestRelease)}
                  </span>
                `}
                <${PopoverMenu}
                  triggerLabel=${`정렬·필터${activeFilterSuffix} ▾`}
                  triggerTestId="paused-controls-trigger"
                  popoverTestId="paused-controls-menu"
                  align="right"
                  ariaLabel="일시 중지 런타임 정렬 및 사유 필터"
                  items=${pausedControlItems}
                />
              </div>
            `}
          </div>

          ${pausedPanelOpen && html`
            <p style=${{ margin: 0, fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>
              할당량 소진·결제 거절로 자동 우회 중인 런타임입니다. 해제 시각이 지나면 자동으로 다시 호출됩니다.
            </p>

            <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}>
              ${pausedGroups.map((group) => {
                const isOpen = expandedGroups.has(group.provider)
                const rel = formatReleaseSummary(group.soonestUntil, group.soonestResetStated, nowUnix)
                const hasPayment = group.causes.includes('payment_refused')
                const showEstimated = rel.isEstimated
                return html`
                  <div
                    key=${group.provider}
                    data-testid=${`paused-group-${group.provider}`}
                    style=${{
                      border: `1px solid ${hasPayment ? 'var(--err-border)' : 'var(--line-1)'}`,
                      borderRadius: 'var(--radius-sm)',
                      background: 'var(--bg-1)',
                    }}
                  >
                    <button
                      type="button"
                      className="ap-disclosure-trigger"
                      aria-expanded=${isOpen}
                      onClick=${() => togglePausedGroup(group.provider)}
                      style=${{
                        flexWrap: 'wrap',
                        padding: 'var(--sp-2) var(--sp-3)',
                        borderRadius: 'var(--radius-sm)',
                        color: 'var(--fg-1)',
                      }}
                    >
                      <span style=${{ display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap', minWidth: 0 }}>
                        <span aria-hidden="true" style=${{ color: 'var(--fg-3)' }}>${isOpen ? '▾' : '▸'}</span>
                        <span style=${{ fontWeight: 600, fontSize: 'var(--fs-13)' }}>${group.displayName}</span>
                        ${group.displayName !== group.provider && html`
                          <span className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>${group.provider}</span>
                        `}
                        ${group.accountLineText && html`
                          <span className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>${group.accountLineText}</span>
                        `}
                        ${group.causes.map((cause) => {
                          const meta = quotaRestCauseMeta(cause)
                          return html`
                            <span
                              key=${cause}
                              style=${{
                                ...causeBadgeStyle(meta.tone),
                                padding: 'var(--sp-0) var(--sp-2)',
                                borderRadius: 'var(--radius-pill)',
                                fontSize: 'var(--fs-11)',
                                fontWeight: 600,
                                whiteSpace: 'nowrap',
                              }}
                            >
                              ${meta.label}
                            </span>
                          `
                        })}
                      </span>

                      <span className="mono tnum" style=${{ display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap', fontSize: 'var(--fs-12)' }}>
                        <span style=${{ color: 'var(--fg-2)', fontWeight: 600 }}>
                          ${group.restingCount}/${group.totalInProvider} 중지
                        </span>
                        <span style=${{ color: rel.isSoon ? 'var(--ok-fg)' : 'var(--fg-2)' }}>
                          ${rel.isSoon ? `곧 해제 · ${rel.countdown}` : rel.countdown}${rel.localTime ? ` (${rel.localTime})` : ''}
                        </span>
                        ${showEstimated && html`
                          <span
                            title="제공자가 정확한 리셋 시각을 명시하지 않아 서버 재시도 예정 시각을 표시합니다."
                            style=${{
                              padding: 'var(--sp-0) var(--sp-1)',
                              borderRadius: 'var(--radius-sm)',
                              border: '1px solid var(--line-2)',
                              background: 'var(--bg-2)',
                              color: 'var(--fg-3)',
                              fontSize: 'var(--fs-11)',
                            }}
                          >
                            예상
                          </span>
                        `}
                      </span>
                    </button>

                    ${isOpen && html`
                      <div
                        data-testid=${`paused-group-body-${group.provider}`}
                        style=${{
                          display: 'flex',
                          flexDirection: 'column',
                          gap: 'var(--sp-1)',
                          padding: 'var(--sp-2) var(--sp-3)',
                          borderTop: '1px solid var(--line-1)',
                          borderBottomLeftRadius: 'var(--radius-sm)',
                          borderBottomRightRadius: 'var(--radius-sm)',
                          background: 'var(--bg-2)',
                        }}
                      >
                        ${group.runtimes.map((rt) => {
                          const rMeta = quotaRestCauseMeta(rt.quota_rest.cause)
                          const rRel = formatReleaseSummary(rt.quota_rest.until, rt.quota_rest.reset_stated, nowUnix)
                          return html`
                            <div
                              key=${rt.id}
                              style=${{
                                display: 'flex',
                                alignItems: 'center',
                                justifyContent: 'space-between',
                                gap: 'var(--sp-2)',
                                flexWrap: 'wrap',
                                padding: 'var(--sp-1) var(--sp-2)',
                                borderRadius: 'var(--radius-sm)',
                                background: 'var(--bg-1)',
                                border: '1px solid var(--line-1)',
                              }}
                            >
                              <span style=${{ display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap', minWidth: 0 }}>
                                <span style=${{ fontWeight: 600, fontSize: 'var(--fs-12)' }}>${rt.model || rt.id}</span>
                                ${rt.model && rt.model !== rt.id && html`
                                  <span className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
                                    ${rt.id}
                                  </span>
                                `}
                                ${rt.is_default && html`
                                  <span style=${{ padding: 'var(--sp-0) var(--sp-1)', borderRadius: 'var(--radius-pill)', background: 'var(--info-soft)', border: '1px solid var(--info-border)', color: 'var(--info-fg)', fontSize: 'var(--fs-11)', fontWeight: 600 }}>
                                    기본
                                  </span>
                                `}
                              </span>
                              <span className="mono tnum" style=${{ display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap', fontSize: 'var(--fs-11)' }}>
                                <span style=${{ ...causeBadgeStyle(rMeta.tone), padding: 'var(--sp-0) var(--sp-2)', borderRadius: 'var(--radius-pill)', fontWeight: 600 }}>
                                  ${rMeta.shortLabel}
                                </span>
                                <span style=${{ color: rRel.isSoon ? 'var(--ok-fg)' : 'var(--fg-2)' }}>
                                  ${rRel.countdown}${rRel.localTime ? ` (${rRel.localTime})` : ''}
                                </span>
                                ${rRel.isEstimated && html`
                                  <span style=${{ padding: 'var(--sp-0) var(--sp-1)', borderRadius: 'var(--radius-sm)', border: '1px solid var(--line-2)', background: 'var(--bg-2)', color: 'var(--fg-3)' }}>
                                    예상
                                  </span>
                                `}
                              </span>
                            </div>
                          `
                        })}

                        <div style=${{ display: 'flex', justifyContent: 'flex-end', gap: 'var(--sp-2)', paddingTop: 'var(--sp-1)', flexWrap: 'wrap' }}>
                          ${canManageProviders && !adminLocked && html`
                            <button
                              type="button"
                              className="btn-ghost"
                              style=${{ padding: 'var(--sp-0) var(--sp-2)', fontSize: 'var(--fs-11)' }}
                              onClick=${() => props.onNavigate(`${ROUTE.settings}?key=providers.${encodeURIComponent(group.provider)}`)}
                            >
                              설정 열기
                            </button>
                          `}
                          ${canManageProviders && hasPayment && html`
                            <button
                              type="button"
                              className="btn-primary"
                              style=${{ padding: 'var(--sp-0) var(--sp-2)', fontSize: 'var(--fs-11)' }}
                              onClick=${() => props.onNavigate(credentialsPath(session))}
                            >
                              자격 증명 관리
                            </button>
                          `}
                        </div>
                      </div>
                    `}
                  </div>
                `
              })}
            </div>
          `}
        </section>
      `}

      <${RuntimeLivenessPanel} runtimes=${resolvedData?.runtimes ?? []} nowUnix=${nowUnix} />

      <!-- Provider Usage History UPlotChart (Strictly days=1|7|14 & HTTP 200 unavailable honesty) -->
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

// Re-export helpers for targeted verification tests
export type { Observed as QuotaObserved }
export { formatUnixTime }
