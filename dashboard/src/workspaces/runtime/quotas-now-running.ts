/**
 * Quotas · 지금, the top: the turns running now (RFC
 * quotas-says-who-works-what-is-usable-and-when-limits-free, D2). The account,
 * then the model, then one row per open Keeper turn: the Keeper, what the turn
 * is doing and when it last moved. The rows stay open and in Keeper order, so a
 * row moves only when its turn goes to another runtime.
 */

import { html } from '../../lib/html'
import { useMemo } from 'react'
import { formatObserved, type Observed } from '../../core'
import { formatRelativeSec } from '../../lib/format-time'
import { keeperPath } from '../../routes/paths'
import type { FleetTurnPreviews } from '../keepers/fleet-turn-previews'
import { useNowMs } from '../keepers/turn-elapsed'
import type { EnrichedQuotaScope } from './quota-scope-view'
import { formatQuotaClock, formatQuotaInstant } from './quotas-freshness'
import { accountTitlesByScopeId } from './quotas-overview-model'
import { readNotice, type OverviewRead } from './quotas-overview-parts'
import {
  groupRunningTurns,
  RUNNING_ACTIVITY_LABEL,
  runningTurnsHead,
  runningTurnsView,
  type KeeperTurnRead,
  type RunningAccountGroup,
  type RunningModelGroup,
  type RunningTurnRow,
} from './running-turns-view'
import type { RuntimeResolvedPayload, SetupAccountEmail } from './types'
import './quotas-now-running.css'

export interface NowRunningTurnsProps {
  readonly turns: Observed<ReadonlyMap<string, KeeperTurnRead>>
  readonly previews: FleetTurnPreviews
  readonly resolved: OverviewRead<RuntimeResolvedPayload>
  readonly accounts: OverviewRead<readonly EnrichedQuotaScope[]>
  readonly accountEmails: ReadonlyMap<string, SetupAccountEmail>
  readonly onNavigate: (path: string) => void
}

const NO_RUNTIMES: ReadonlyMap<string, never> = new Map<string, never>()

/** The account of each runtime an account read lists, in the words the
 *  account rows use. */
function useAccountByRuntime(
  accounts: OverviewRead<readonly EnrichedQuotaScope[]>,
  accountEmails: ReadonlyMap<string, SetupAccountEmail>,
): ReadonlyMap<string, string> {
  return useMemo(() => {
    if (accounts.kind !== 'ready') return NO_RUNTIMES
    const titles = accountTitlesByScopeId(accounts.data, accountEmails)
    return new Map(
      accounts.data.flatMap((item) =>
        item.scope.runtime_ids.map((id) => [id, titles.get(item.key) ?? item.displayName] as const),
      ),
    )
  }, [accounts, accountEmails])
}

function turnsNotice(turns: Exclude<Observed<unknown>, { kind: 'value' }>) {
  switch (turns.kind) {
    case 'loading':
      return readNotice({ kind: 'loading' })
    case 'failed':
      return readNotice({ kind: 'failed', message: `턴 조회 오류: ${turns.error.message}` })
    case 'absent':
    case 'unreported':
      return readNotice({ kind: 'unread', text: formatObserved(turns) })
  }
}

function RunningTurnLine(props: {
  readonly row: RunningTurnRow
  readonly nowSec: number
  readonly onNavigate: (path: string) => void
}) {
  const { row, nowSec } = props
  const activity = row.tools.length > 0
    ? `${RUNNING_ACTIVITY_LABEL[row.activity]} ${row.tools.join(', ')}`
    : RUNNING_ACTIVITY_LABEL[row.activity]
  return html`
    <li className="qo-now-turn" data-activity=${row.activity} data-testid=${`qo-now-turn-${row.keeper}`}>
      <button
        type="button"
        className="qo-now-turn-keeper"
        title="Keeper 대화 열기"
        onClick=${() => props.onNavigate(keeperPath(row.keeper, 'chat'))}
      >${row.keeper}</button>
      <span className="qo-now-turn-activity" data-testid="qo-now-turn-activity">${activity}</span>
      <span className="qo-now-turn-moved tnum" title=${formatQuotaInstant(row.movedAt, nowSec)}>
        ${formatQuotaClock(row.movedAt, nowSec)}
        <span className="qo-now-turn-ago"> (${formatRelativeSec(Math.round(nowSec - row.movedAt))})</span>
      </span>
    </li>
  `
}

function accountGroupTitle(group: RunningAccountGroup): string {
  switch (group.kind) {
    case 'account':
      return group.account
    case 'unnamed_account':
      return '계정 모름'
    case 'before_attempt':
      return '런타임 고르기 전'
  }
}

function TurnRows(props: {
  readonly rows: readonly RunningTurnRow[]
  readonly nowSec: number
  readonly onNavigate: (path: string) => void
}) {
  return html`
    <ul className="qo-now-turn-rows">
      ${props.rows.map((row) => html`
        <${RunningTurnLine} key=${row.keeper} row=${row} nowSec=${props.nowSec} onNavigate=${props.onNavigate} />
      `)}
    </ul>
  `
}

function AccountGroup(props: {
  readonly group: RunningAccountGroup
  readonly nowSec: number
  readonly onNavigate: (path: string) => void
}) {
  const { group, nowSec, onNavigate } = props
  const model = (held: RunningModelGroup) => html`
    <li key=${held.model} className="qo-now-turn-model-group" data-testid="qo-now-turn-model-group">
      <p className="qo-now-turn-model mono" title=${held.runtimeIds.join(', ')}>${held.model}</p>
      <${TurnRows} rows=${held.rows} nowSec=${nowSec} onNavigate=${onNavigate} />
    </li>
  `
  return html`
    <li className="qo-now-turn-account-group" data-testid="qo-now-turn-account-group">
      <p className="qo-now-turn-account">
        <span data-testid="qo-now-turn-account">${accountGroupTitle(group)}</span>
        <span className="qo-now-turn-count tnum"> · 턴 ${group.turns}</span>
      </p>
      ${group.kind === 'before_attempt'
        ? html`<${TurnRows} rows=${group.rows} nowSec=${nowSec} onNavigate=${onNavigate} />`
        : html`<ul className="qo-now-turn-models">${group.models.map(model)}</ul>`}
    </li>
  `
}

export function NowRunningTurns(props: NowRunningTurnsProps) {
  const { turns, previews, resolved } = props
  const accountByRuntime = useAccountByRuntime(props.accounts, props.accountEmails)
  const runtimes = useMemo(
    () => (resolved.kind === 'ready' ? new Map(resolved.data.runtimes.map((rt) => [rt.id, rt])) : NO_RUNTIMES),
    [resolved],
  )
  const view = useMemo(
    () => (turns.kind === 'value' ? runningTurnsView(turns.data, previews, runtimes, accountByRuntime) : null),
    [turns, previews, runtimes, accountByRuntime],
  )
  // "n초 전" counts each second while a turn runs; the page clock carries
  // fractions of a second, and whole seconds are what a person reads.
  const nowSec = useNowMs(view !== null && view.rows.length > 0) / 1000

  return html`
    <section className="qo-section qo-now-running" data-testid="qo-now-running" aria-label="지금 도는 것">
      <header className="qo-head">
        <h4>지금 도는 것</h4>
        ${view !== null && html`
          <div className="qo-aside">
            <span className="qo-now-running-head tnum" data-testid="qo-now-running-head">${runningTurnsHead(view)}</span>
          </div>
        `}
      </header>
      ${turns.kind !== 'value'
        ? turnsNotice(turns)
        : view !== null && html`
            ${view.rows.length === 0
              ? html`<p className="qo-now-note" data-testid="qo-now-running-none">지금 도는 턴이 없어요.</p>`
              : html`
                  <ul className="qo-now-running-list" data-testid="qo-now-running-list">
                    ${groupRunningTurns(view.rows).map((group) => html`
                      <${AccountGroup}
                        key=${group.kind === 'account' ? `account:${group.account}` : group.kind}
                        group=${group}
                        nowSec=${nowSec}
                        onNavigate=${props.onNavigate}
                      />
                    `)}
                  </ul>
                `}
            ${view.unread.length > 0 && html`
              <p className="qo-now-note" data-testid="qo-now-running-unread">
                턴을 읽지 못한 Keeper ${view.unread.length} · ${view.unread.join(', ')}
              </p>
            `}
          `}
    </section>
  `
}
