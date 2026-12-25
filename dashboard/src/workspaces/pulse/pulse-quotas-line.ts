/**
 * Pulse's Quotas line (RFC Quotas D10): 「턴 열림 a · 쓸 수 있는 계정 k ·
 * 막힘 x · 24h 비용 $c」. Each count comes from the function 「지금 실행」
 * and the usage tab use, so the line and the tab show the same numbers. A
 * session that may not read the operator's accounts and costs sees the turns
 * alone.
 */
import { useMemo } from 'react'
import { useLateRead } from '../../core/late-read'
import { formatObserved, observedAbsent, type Observed } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { ROUTE } from '../../routes/paths'
import { openScreenLabel } from '../../routes/screen-name'
import { NO_FLEET_TURN_PREVIEWS } from '../keepers/fleet-turn-previews'
import type { RuntimeMetrics24hSnapshot } from '../../api/runtime-metrics'
import { tokenTotals } from '../runtime/quotas-tokens-model'
import {
  runningTurnsView,
  type KeeperTurnRead,
  type RunningAccount,
} from '../runtime/running-turns-view'
import { accountStandingRead, groupAccountsByStanding, laneRuntimeIds } from '../runtime/standing-view'
import {
  formatUsd,
  type RuntimeAccountsPayload,
  type RuntimeResolution,
  type RuntimeResolvedPayload,
} from '../runtime/types'
import { useRunningTurns } from '../runtime/use-running-turns'

export type PulseQuotasPartKey = 'open_turns' | 'usable_accounts' | 'blocked_accounts' | 'cost_24h'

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

/** The operator's reads; `null` for a session that may not read them. */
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

// The count of open turns needs no runtime and no account.
const NO_RUNTIMES: ReadonlyMap<string, RuntimeResolution> = new Map()
const NO_ACCOUNTS: ReadonlyMap<string, RunningAccount> = new Map()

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

function openTurnsPart(turns: Observed<ReadonlyMap<string, KeeperTurnRead>>): PulseQuotasPart {
  const base = { key: 'open_turns', label: '턴 열림', mark: null } as const
  if (turns.kind !== 'value') {
    return { ...base, text: formatObserved(turns, () => ''), tone: 'plain', note: failureOf(turns) }
  }
  // The rows 「지금 실행」 lists, and the Keepers whose turn it could not read.
  const view = runningTurnsView(turns.data, NO_FLEET_TURN_PREVIEWS, NO_RUNTIMES, NO_ACCOUNTS)
  const count = String(view.rows.length)
  if (view.unread.length === 0) return { ...base, text: count, tone: 'plain', note: null }
  return {
    ...base,
    text: `${count} · 미확인 ${view.unread.length}`,
    tone: 'warn',
    note: `턴을 읽지 못한 Keeper ${view.unread.length} · ${view.unread.join(', ')}`,
  }
}

function costText(metrics: RuntimeMetrics24hSnapshot): string {
  if (metrics.state !== 'ready') return '읽지 못함'
  // No runtime was called that day: nothing was spent, and nothing went unreported.
  if (metrics.runtimes.length === 0) return '호출 없음'
  const cost = tokenTotals(metrics.runtimes).costUsd
  return cost === null ? '미보고' : formatUsd(cost)
}

export function pulseQuotasLine(
  turns: Observed<ReadonlyMap<string, KeeperTurnRead>>,
  operator: PulseOperatorReads | null,
  late: PulseLateReads,
): readonly PulseQuotasPart[] {
  const openTurns = openTurnsPart(turns)
  if (operator === null) return [openTurns]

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
    openTurns,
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

const NOT_READ: Observed<never> = observedAbsent()

/** The line under the Pulse strip. It reads the open turns itself, so the
 *  turn frames it listens to draw this line again and not the whole page. */
export function PulseQuotasLine(props: {
  readonly operator: PulseOperatorReads | null
  readonly onNavigate: (path: string) => void
}) {
  const running = useRunningTurns()
  const { operator } = props
  const accountsLate = useLateRead(operator?.accounts ?? NOT_READ)
  const resolvedLate = useLateRead(operator?.resolved ?? NOT_READ)
  const metricsLate = useLateRead(operator?.metrics ?? NOT_READ)
  const parts = useMemo(
    () => pulseQuotasLine(running.turns, operator, { accounts: accountsLate || resolvedLate, metrics: metricsLate }),
    [running.turns, operator, accountsLate, resolvedLate, metricsLate],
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
