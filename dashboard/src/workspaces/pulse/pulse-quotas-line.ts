/**
 * Pulse's Quotas line (RFC Quotas D10): 「턴 열림 a · 쓸 수 있는 계정 k ·
 * 막힘 x · 24h 비용 $c」. Each count comes from the function Quotas · 지금
 * and the usage tab use, so the line and the tab show the same numbers. A
 * session that may not read the operator's accounts and costs sees the turns
 * alone.
 */
import { useMemo, type ReactNode } from 'react'
import { formatObserved, type Observed } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { ROUTE } from '../../routes/paths'
import { NO_FLEET_TURN_PREVIEWS } from '../keepers/fleet-turn-previews'
import type { RuntimeMetrics24hSnapshot } from '../runtime/quota-scope-view'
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

export interface PulseQuotasPart {
  readonly key: PulseQuotasPartKey
  readonly label: string
  /** The count, or the state of a read that holds none. */
  readonly text: string
  /** `warn` when no account is usable or some account is blocked. */
  readonly tone: 'plain' | 'warn'
  /** Why a read failed, in the server's words; `null` otherwise. */
  readonly failure: string | null
}

/** The operator's reads; `null` for a session that may not read them. */
export interface PulseOperatorReads {
  readonly accounts: Observed<RuntimeAccountsPayload>
  readonly resolved: Observed<RuntimeResolvedPayload>
  readonly metrics: Observed<RuntimeMetrics24hSnapshot>
}

function failureOf(read: Observed<unknown>): string | null {
  return read.kind === 'failed' ? read.error.message : null
}

interface AccountCounts {
  readonly usable: number
  readonly blocked: number
}

// The count of open turns needs no runtime and no account.
const NO_RUNTIMES: ReadonlyMap<string, RuntimeResolution> = new Map()
const NO_ACCOUNTS: ReadonlyMap<string, RunningAccount> = new Map()

/** Quotas · 지금's 확인됨 and 막힘 groups, over the lanes of the runtime
 *  document; the first read that holds no value says why there is none. */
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
    ...accounts,
    data: { usable: groups.verified.length, blocked: groups.blocked.length },
    stale: accounts.stale || resolved.stale,
  }
}

export function pulseQuotasLine(
  turns: Observed<ReadonlyMap<string, KeeperTurnRead>>,
  operator: PulseOperatorReads | null,
): readonly PulseQuotasPart[] {
  const openTurns: PulseQuotasPart = {
    key: 'open_turns',
    label: '턴 열림',
    text: formatObserved(turns, (read) =>
      String(runningTurnsView(read, NO_FLEET_TURN_PREVIEWS, NO_RUNTIMES, NO_ACCOUNTS).rows.length),
    ),
    tone: 'plain',
    failure: failureOf(turns),
  }
  if (operator === null) return [openTurns]

  const counts = accountCounts(operator.accounts, operator.resolved)
  const known = counts.kind === 'value' ? counts.data : null
  return [
    openTurns,
    {
      key: 'usable_accounts',
      label: '쓸 수 있는 계정',
      text: formatObserved(counts, (c) => String(c.usable)),
      tone: known !== null && known.usable === 0 ? 'warn' : 'plain',
      failure: failureOf(counts),
    },
    {
      key: 'blocked_accounts',
      label: '막힘',
      text: formatObserved(counts, (c) => String(c.blocked)),
      tone: known !== null && known.blocked > 0 ? 'warn' : 'plain',
      failure: failureOf(counts),
    },
    {
      key: 'cost_24h',
      label: '24h 비용',
      text: formatObserved(operator.metrics, (metrics) => {
        if (metrics.state !== 'ready') return '읽지 못함'
        const cost = tokenTotals(metrics.runtimes).costUsd
        return cost === null ? '미보고' : formatUsd(cost)
      }),
      tone: 'plain',
      failure: failureOf(operator.metrics),
    },
  ]
}

/** The line under the Pulse strip. It reads the open turns itself, so a turn
 *  preview that moves draws the line again and not the whole page. */
export function PulseQuotasLine(props: {
  readonly operator: PulseOperatorReads | null
  readonly onNavigate: (path: string) => void
  /** Marks for a read that is late or failed to refresh. */
  readonly children?: ReactNode
}) {
  const running = useRunningTurns()
  const parts = useMemo(() => pulseQuotasLine(running.turns, props.operator), [running.turns, props.operator])
  return html`
    <section className="pulse-quotas-line" data-testid="pulse-quotas-line" aria-label="Quotas 요약">
      <span className="pulse-quotas-parts tnum">
        ${parts.map((part) => html`
          <span
            key=${part.key}
            className="pulse-quotas-part"
            data-part=${part.key}
            data-tone=${part.tone}
            title=${part.failure ?? undefined}
          >
            ${part.label} <strong>${part.text}</strong>
          </span>
        `)}
        ${props.children}
      </span>
      <button type="button" className="btn-ghost" onClick=${() => props.onNavigate(ROUTE.runtimeQuotas)}>
        Quotas →
      </button>
    </section>
  `
}
