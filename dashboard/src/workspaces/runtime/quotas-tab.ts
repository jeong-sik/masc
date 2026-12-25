/**
 * Observability → 사용량 · 한도: two screens over one set of reads (RFC
 * quotas-says-who-works-what-is-usable-and-when-limits-free, D1). What was
 * spent is on Usage (usage-tab.ts).
 *
 * - 지금 실행 (quotas-now-view.ts): whether Keepers can work, the runtimes resting,
 *   and the requests running now.
 * - 한도 (quotas-limits-view.ts): what each account has left; a row opens
 *   the account drawer (quotas-account-drawer.ts).
 * - This file reads for both, so going from one to the other does not read
 *   again. The header says when the screen's oldest read arrived, or
 *   that a re-read failed and when the last one succeeded (D11,
 *   quotas-freshness.ts). Operator accounts (GraphQL Query.runtimeAccounts) and
 *   their usage history (GraphQL Query.providerUsageHistory) are Admin reads
 *   (operator-accounts-read.ts), so the menu opens limits to an Admin alone.
 * - Keys and CLI logins are not managed here: a member's own in Account →
 *   모델 계정, the shared ones on the Models screen (credentialsPath).
 */

import { html } from '../../lib/html'
import { NAV_L2_SEGMENT_COPY, resolveCopy } from '../../lib/copy'
import { useEffect, useMemo, useRef, useState } from 'react'
import { graphql } from 'relay-runtime'
import type {
  QuotasTabKeeperGatewaySpendQuery,
  QuotasTabKeeperGatewaySpendQuery$data,
} from '../../__generated__/QuotasTabKeeperGatewaySpendQuery.graphql'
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
  type AuthSession,
  type Observed,
} from '../../core'
import { followReads } from '../../core/observer-notice'
import { ReadAgain } from '../../components/common/read-state'
import { restClockDelayMs, someRestIsOver } from './quota-rest-groups'
import { loginsOf } from './call-words'
import { loadModelSettings, modelSettings } from './model-names'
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
  modelsPathOf,
  summarizeScopeHistory,
  type EnrichedQuotaScope,
} from './quota-scope-view'
import type { AccountHistoryRead } from './quotas-account-drawer'
import type { QuotasOverviewProps } from './quotas-overview'
import type { OverviewRead } from './quotas-overview-parts'
import { QuotasLimitsView } from './quotas-limits-view'
import { QuotasNowView } from './quotas-now-view'
import { loadRunningLaneRuns, readRunningLaneRuns } from './use-running-lane-runs'
import { scopeReportsOpencodeGoUsage } from './quotas-gateway-spend'
import { freshnessText, tabFreshness } from './quotas-freshness'
import {
  loadRuntimeResolved,
  RUNTIME_RESOLVED_KEY,
  RUNTIME_RESOLVED_NOTICES,
  RUNTIME_RESOLVED_READS,
  RUNTIME_RESOLVED_TTL_MS,
  type KeeperGatewaySpendPayload,
  type ProviderUsageHistoryResponse,
  type ProviderUsageScope,
  type RuntimeAccountsPayload,
  type RuntimeResolvedPayload,
  type WorkspaceViewProps,
} from './types'
import { ROUTE } from '../../routes/paths'
import { decodeFailed } from '../../core/transport'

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
    return err(decodeFailed('Query.keeperGatewaySpend: "rows" 는 배열이어야 합니다.', 'invalid_keeper_gateway_spend'))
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

/** Where this session signs in again or changes a key: an Admin the shared
 *  accounts, a member their own. */
function credentialsPath(session: AuthSession, scope: ProviderUsageScope): string {
  return canAccessAdmin(session) ? modelsPathOf(scope) : ROUTE.accountProviders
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
  if (resolved.kind === 'failed') return { kind: 'failed', message: `모델 목록 조회 오류: ${resolved.error.message}` }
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
      return { kind: 'unread', text: '모델 목록을 읽지 못했습니다.' }
    case 'absent':
    case 'unreported':
      return { kind: 'unread', text: formatObserved(obs) }
  }
}

function readAccountHistory(scope: ProviderUsageScope): AccountHistoryRead {
  const obs = readProviderUsageHistory()
  return {
    history: obs.kind === 'value' ? summarizeScopeHistory(scope, obs.data) : null,
    note: historyNoteOf(obs),
  }
}

/** Why the drawer's usage history is missing or short of what was reported. */
function historyNoteOf(obs: Observed<ProviderUsageHistoryResponse>): string | null {
  switch (obs.kind) {
    case 'loading':
      return '불러오는 중…'
    case 'failed':
      return `읽지 못했습니다: ${obs.error.message}`
    case 'absent':
    case 'unreported':
      return null
    case 'value': {
      if (obs.data.state === 'unavailable') return `읽지 못했습니다: ${obs.data.reason}`
      const lost = obs.data.unreadable_reports + obs.data.undecodable_points
      return lost > 0 ? `읽지 못한 기록 ${lost}건은 빠져 있습니다.` : null
    }
  }
}

type QuotasScreen = 'quotas' | 'quotas-limits'

export function QuotasTab(props: WorkspaceViewProps & { readonly screen: QuotasScreen }) {
  const { screen } = props
  const session = authSession.value
  const epoch = sessionEpoch.value
  const canManagePersonal = canAccessMemberWorkspace(session)
  const canManageHost = canAccessAdmin(session)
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
  const gatewaySpendObs = resourceCache.observe<KeeperGatewaySpendPayload>(QUOTAS_GATEWAY_SPEND_KEY).value
  const settings = modelSettings.value
  const laneRunsObs = readRunningLaneRuns()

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
        loadProviderUsageHistory(reason),
        loadModelSettings(reason),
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
  }, [session.kind, epoch, canManagePersonal, canManageHost])

  useEffect(() => {
    // The runtime document follows its notice below.
    const watchedTopics = new Set([
      'provider_usage',
      'provider_standing',
      'quota',
      'provider_accounts',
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
  }, [session.kind, epoch, canManageHost])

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
  }, [restEnds, clockLooks, session.kind, epoch, canManageHost])
  const accountEmails = useMemo(() => loginsOf(settings), [settings])

  const accountsData = accountsObs.kind === 'value' ? accountsObs.data : null
  const enrichedScopes = useMemo(
    () => enrichQuotaScopes({
      scopes: accountsData?.provider_usage_windows ?? [],
      accountEmails,
      runtimes: resolvedData?.runtimes ?? [],
      lanes: resolvedData?.lanes ?? [],
      assignments: resolvedData?.assignments ?? [],
      nowUnix,
    }),
    [accountsData, resolvedData, accountEmails, nowUnix],
  )

  const overview: QuotasOverviewProps = {
    resolved: resolvedRead(resolvedObs),
    accounts: accountsRead(accountsObs, resolvedObs, enrichedScopes, accountsAdminOnly),
    accountEmails,
    gatewaySpend: {
      days: GATEWAY_SPEND_WINDOW_DAYS,
      payload: gatewaySpendObs.kind === 'value' ? gatewaySpendObs.data : null,
      error: gatewaySpendObs.kind === 'failed' ? gatewaySpendObs.error.message : null,
    },
    nowUnix,
  }
  const credentialsHref = (scope: ProviderUsageScope) => credentialsPath(session, scope)
  // The reads each screen draws from. A member's accounts and run reads are
  // absent and give no time.
  const showGatewaySpend = overview.accounts.kind === 'ready'
    && overview.accounts.data.some(({ scope }) => scopeReportsOpencodeGoUsage(scope))
  const screenReads: Readonly<Record<QuotasScreen, readonly Observed<unknown>[]>> = {
    quotas: [resolvedObs, accountsObs, laneRunsObs],
    'quotas-limits': showGatewaySpend ? [accountsObs, resolvedObs, gatewaySpendObs] : [accountsObs, resolvedObs],
  }
  const freshness = tabFreshness(screenReads[screen])
  // An account's drawer says by itself that its past usage could not be read; the button to read it again is the head's.
  const pressReads = screen === 'quotas-limits' ? [...screenReads[screen], readProviderUsageHistory()] : screenReads[screen]
  // The open runs are drawn on 지금 실행 alone, which reads them on mount
  // and on the stream; the button reads them with the rest of that screen.
  const refresh = () => Promise.all([loadAll('manual'), screen === 'quotas' ? loadRunningLaneRuns('manual') : null])
  // A section that failed with nothing kept says so in its own alert. A kept
  // value hides its failure, so the head is the only place that says it.
  const headIsAlert = freshness.kind === 'failed' && freshness.lastSuccessAtMs !== null

  return html`
    <div className="ov" data-testid="runtime-quotas-tab">
      <header className="ov-head">
        <div>
          <h1>${resolveCopy(NAV_L2_SEGMENT_COPY[screen])}</h1>
          <p
            className=${freshness.kind === 'failed' ? 'ov-sub qo-note-failed' : 'ov-sub'}
            role=${headIsAlert ? 'alert' : undefined}
            data-testid="quotas-freshness"
          >
            ${freshnessText(freshness, nowUnix)}
          </p>
        </div>
        <${ReadAgain} reads=${pressReads} onReread=${refresh} />
      </header>

      ${resolvedObs.kind === 'failed' && html`
        <div className="ap-error" role="alert">할당량 요약 조회 실패: ${resolvedObs.error.message}</div>
      `}

      ${screen === 'quotas' && html`
        <${QuotasNowView}
          overview=${overview}
          canManageHost=${canManageHost}
          onNavigate=${props.onNavigate}
        />
      `}
      ${screen === 'quotas-limits' && html`
        <${QuotasLimitsView}
          overview=${overview}
          enrichedScopes=${enrichedScopes}
          nowUnix=${nowUnix}
          canManageProviders=${canManageProviders}
          readHistory=${readAccountHistory}
          credentialsHref=${credentialsHref}
          onInspect=${props.onInspect}
          onNavigate=${props.onNavigate}
        />
      `}
    </div>
  `
}
