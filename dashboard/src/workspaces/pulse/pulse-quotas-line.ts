/**
 * Pulse's Quotas line (RFC Quotas D10): 「쓸 수 있는 계정 k · 막힘 x · 24h
 * 비용 $c」. Each count comes from the function 「지금 실행」 and the usage tab
 * use, so the line and the tab show the same numbers. A session that may not
 * read the operator's accounts and costs has no line. The Keepers that run a
 * turn are the first card above it.
 */
import { useMemo } from 'react'
import { useLateRead } from '../../core/late-read'
import { formatObserved, type Observed } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { ROUTE } from '../../routes/paths'
import { openScreenLabel } from '../../routes/screen-name'
import type { RuntimeMetrics24hSnapshot } from '../../api/runtime-metrics'
import { reportedCostUsd } from '../runtime/quotas-tokens-model'
import { accountStandingRead, groupAccountsByStanding, laneRuntimeIds } from '../runtime/standing-view'
import {
  formatUsd,
  type RuntimeAccountsPayload,
  type RuntimeResolvedPayload,
} from '../runtime/types'

export type PulseQuotasPartKey = 'usable_accounts' | 'blocked_accounts' | 'cost_24h'

/** A read behind a part that stayed stale too long, or whose refresh failed
 *  while the last value is still shown. */
export type PulseQuotasMark = '지연됨' | '갱신 실패'

export interface PulseQuotasPart {
  readonly key: PulseQuotasPartKey
  readonly label: string
  /** The count, or the state of a read that holds none. */
  readonly text: string
  /** `warn` when an account is blocked or the count covers only part of
   *  what it counts. */
  readonly tone: 'plain' | 'warn'
  readonly mark: PulseQuotasMark | null
  /** What the count leaves out, or why a read failed in the server's words. */
  readonly note: string | null
}

export interface PulseOperatorReads {
  readonly accounts: Observed<RuntimeAccountsPayload>
  readonly resolved: Observed<RuntimeResolvedPayload>
  readonly metrics: Observed<RuntimeMetrics24hSnapshot>
}

/** Which operator reads have stayed stale past the late threshold. */
export interface PulseLateReads {
  readonly accounts: boolean
  readonly metrics: boolean
}

interface AccountCounts {
  /** Called in its turn, whether it has answered since the server started or
   *  not: after a restart nobody has, and the accounts are as good as before. */
  readonly usable: number
  readonly blocked: number
}

function failureOf(read: Observed<unknown>): string | null {
  return read.kind === 'failed' ? read.error.message : null
}

function refreshFailureOf(read: Observed<unknown>): string | null {
  return read.kind === 'value' && read.refreshError !== undefined ? read.refreshError.message : null
}

function markOf(refreshFailed: boolean, late: boolean): PulseQuotasMark | null {
  if (refreshFailed) return '갱신 실패'
  return late ? '지연됨' : null
}

/** The accounts of 「지금 실행」 that are called and those that are 막힘, over
 *  the lanes of the runtime document; the first read that holds no value says why there is none. */
function accountCounts(
  accounts: Observed<RuntimeAccountsPayload>,
  resolved: Observed<RuntimeResolvedPayload>,
): Observed<AccountCounts> {
  if (accounts.kind !== 'value') return accounts
  if (resolved.kind !== 'value') return resolved
  const laneIds = laneRuntimeIds(resolved.data)
  const groups = groupAccountsByStanding(accounts.data.provider_usage_windows, (scope) =>
    accountStandingRead(scope, laneIds),
  )
  return {
    kind: 'value',
    data: { usable: groups.verified.length + groups.unverified.length, blocked: groups.blocked.length },
    stale: accounts.stale || resolved.stale,
    updatedAt: Math.min(accounts.updatedAt, resolved.updatedAt),
  }
}

function costText(metrics: RuntimeMetrics24hSnapshot): string {
  if (metrics.state !== 'ready') return '읽지 못함'
  // No runtime was called that day: nothing was spent, and nothing went unreported.
  if (metrics.runtimes.length === 0) return '호출 없음'
  const cost = reportedCostUsd(metrics.runtimes)
  return cost === null ? '미보고' : formatUsd(cost)
}

export function pulseQuotasLine(
  operator: PulseOperatorReads,
  late: PulseLateReads,
): readonly PulseQuotasPart[] {
  const { accounts, resolved, metrics } = operator
  const counts = accountCounts(accounts, resolved)
  const known = counts.kind === 'value' ? counts.data : null
  // An Exact lane registry the server could not read leaves the accounts only
  // its lanes use out of the count, as 「지금 실행」 says (D12).
  const exactUnread =
    resolved.kind === 'value' && resolved.data.exact_lanes.state === 'unavailable'
      ? `내부 작업의 모델을 읽지 못해 Keeper가 쓰는 순서만 비교했습니다 · ${resolved.data.exact_lanes.reason}`
      : null
  const accountsRefreshFailure = refreshFailureOf(accounts) ?? refreshFailureOf(resolved)
  const accountsMark = markOf(accountsRefreshFailure !== null, late.accounts)
  const accountsNote = failureOf(counts) ?? accountsRefreshFailure ?? exactUnread
  const partial = known !== null && exactUnread !== null

  const metricsRefreshFailure = refreshFailureOf(metrics)
  return [
    {
      key: 'usable_accounts',
      label: '쓸 수 있는 계정',
      text: formatObserved(counts, (c) => String(c.usable)),
      tone: partial ? 'warn' : 'plain',
      mark: accountsMark,
      note: accountsNote,
    },
    {
      key: 'blocked_accounts',
      label: '막힘',
      text: formatObserved(counts, (c) => String(c.blocked)),
      tone: partial || (known !== null && known.blocked > 0) ? 'warn' : 'plain',
      mark: accountsMark,
      note: accountsNote,
    },
    {
      key: 'cost_24h',
      label: '24h 비용',
      text: formatObserved(metrics, costText),
      tone: 'plain',
      mark: markOf(metricsRefreshFailure !== null, late.metrics),
      note:
        failureOf(metrics)
        ?? metricsRefreshFailure
        ?? (metrics.kind === 'value' && metrics.data.state !== 'ready' ? metrics.data.reason : null),
    },
  ]
}

/** The line under the Pulse strip. */
export function PulseQuotasLine(props: {
  readonly operator: PulseOperatorReads
  readonly onNavigate: (path: string) => void
}) {
  const { operator } = props
  const accountsLate = useLateRead(operator.accounts)
  const resolvedLate = useLateRead(operator.resolved)
  const metricsLate = useLateRead(operator.metrics)
  const parts = useMemo(
    () => pulseQuotasLine(operator, { accounts: accountsLate || resolvedLate, metrics: metricsLate }),
    [operator, accountsLate, resolvedLate, metricsLate],
  )
  return html`
    <section className="pulse-quotas-line" data-testid="pulse-quotas-line" aria-label="Quotas 요약">
      <span className="pulse-quotas-parts tnum">
        ${parts.map((part) => html`
          <span
            key=${part.key}
            className="pulse-quotas-part"
            data-part=${part.key}
            data-tone=${part.tone}
            title=${part.note ?? undefined}
          >
            ${part.label} <strong>${part.text}</strong>
            ${part.mark !== null && html`
              <span className="pulse-pill pulse-quotas-mark" data-tone="warn">${part.mark}</span>
            `}
          </span>
        `)}
      </span>
      <button type="button" className="btn-ghost" onClick=${() => props.onNavigate(ROUTE.runtimeQuotas)}>
        ${openScreenLabel(ROUTE.runtimeQuotas)} →
      </button>
    </section>
  `
}
