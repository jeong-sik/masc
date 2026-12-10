/**
 * The turns running now, for the top of Quotas · 지금 (RFC
 * quotas-says-who-works-what-is-usable-and-when-limits-free, D2): one row per
 * open Keeper turn with what it is doing and when it last moved, under the
 * account and the model of the runtime its latest attempt went to.
 */

import { observedTurn, type FleetTurnPreviews } from '../keepers/fleet-turn-previews'
import type { KeeperActiveTurn } from '../keepers/types'
import type { RuntimeResolution } from './types'

/** What a turn is doing, in the order the head counts it. `unobserved` is a
 *  turn with no preview, or one whose activity this dashboard does not know. */
export type RunningActivity = 'streaming' | 'tool' | 'waiting' | 'preparing' | 'failed' | 'unobserved'

export const RUNNING_ACTIVITIES: readonly RunningActivity[] = [
  'streaming',
  'tool',
  'waiting',
  'preparing',
  'failed',
  'unobserved',
]

export const RUNNING_ACTIVITY_LABEL: Readonly<Record<RunningActivity, string>> = {
  streaming: '받는 중',
  tool: '도구',
  waiting: '응답 대기',
  preparing: '준비',
  failed: '실패',
  unobserved: '활동 모름',
}

/** A Keeper's row of the turns read. */
export interface KeeperTurnRead {
  readonly status: 'ok' | 'unavailable'
  readonly active: KeeperActiveTurn | null
}

export interface RunningTurnRow {
  readonly keeper: string
  readonly activity: RunningActivity
  /** The tools a tool turn runs, oldest first; empty for other activities. */
  readonly tools: readonly string[]
  /** The runtime of the turn's latest candidate; `null` before the first. */
  readonly runtimeId: string | null
  /** The account an account read lists that runtime under, else the
   *  runtime's provider. `null` when no runtime is named, or when neither
   *  read holds it. */
  readonly account: string | null
  /** The model MASC asks that runtime for. */
  readonly model: string | null
  readonly startedAt: number
  /** When the turn last moved: its preview's time, else its start. */
  readonly movedAt: number
}

export interface RunningTurnsView {
  readonly rows: readonly RunningTurnRow[]
  /** Rows by activity; the counts add up to the number of rows. */
  readonly counts: Readonly<Record<RunningActivity, number>>
  /** Keepers whose turn the server could not read, by name. */
  readonly unread: readonly string[]
}

function runningActivity(activity: string | undefined): RunningActivity {
  switch (activity) {
    case 'streaming':
    case 'tool':
    case 'waiting':
    case 'preparing':
    case 'failed':
      return activity
    default:
      return 'unobserved'
  }
}

/** The tools a tool turn runs. With no open tool to name, the last tool the
 *  turn observed names it, as the TUI's Fleet row does. */
function toolNames(turn: KeeperActiveTurn): readonly string[] {
  const open = (turn.preview?.open_activities ?? []).flatMap((activity) =>
    activity.kind === 'tool' ? [activity.name] : [],
  )
  if (open.length > 0) return open
  const last = turn.preview?.last_tool ?? null
  return last === null ? [] : [last]
}

function nonBlank(text: string): string | null {
  const trimmed = text.trim()
  return trimmed.length > 0 ? trimmed : null
}

/**
 * The rows of the open turns, by Keeper name. A preview the stream brought
 * after the turns read is laid over the turn it belongs to. `accountByRuntime`
 * names the account of each runtime an account read lists; a runtime it does
 * not name is shown by its provider: a session that cannot read accounts, an
 * account read still loading or failed, or a runtime no account lists.
 */
export function runningTurnsView(
  turns: ReadonlyMap<string, KeeperTurnRead>,
  previews: FleetTurnPreviews,
  runtimes: ReadonlyMap<string, RuntimeResolution>,
  accountByRuntime: ReadonlyMap<string, string>,
): RunningTurnsView {
  const counts: Record<RunningActivity, number> = {
    streaming: 0,
    tool: 0,
    waiting: 0,
    preparing: 0,
    failed: 0,
    unobserved: 0,
  }
  const rows: RunningTurnRow[] = []
  const unread: string[] = []
  for (const [keeper, read] of turns) {
    if (read.status === 'unavailable') {
      unread.push(keeper)
      continue
    }
    if (read.active === null) continue
    const turn = observedTurn(read.active, previews.get(keeper))
    const preview = turn.preview ?? null
    const activity = runningActivity(preview?.activity)
    const runtimeId = preview?.runtime_id ?? null
    const runtime = runtimeId === null ? undefined : runtimes.get(runtimeId)
    counts[activity] += 1
    rows.push({
      keeper,
      activity,
      tools: activity === 'tool' ? toolNames(turn) : [],
      runtimeId,
      account:
        runtimeId === null
          ? null
          : accountByRuntime.get(runtimeId)
            ?? (runtime === undefined ? null : nonBlank(runtime.provider) ?? runtime.provider_id),
      model: runtime === undefined ? null : nonBlank(runtime.model),
      startedAt: turn.started_at_unix,
      movedAt: preview?.updated_at_unix ?? turn.started_at_unix,
    })
  }
  rows.sort((a, b) => a.keeper.localeCompare(b.keeper))
  unread.sort((a, b) => a.localeCompare(b))
  return { rows, counts, unread }
}

/** The turns whose latest attempt asked one model, in Keeper order. */
export interface RunningModelGroup {
  /** The model, else the runtime id the document has no model for. */
  readonly model: string
  /** The runtimes those turns went to, by id. */
  readonly runtimeIds: readonly string[]
  readonly rows: readonly RunningTurnRow[]
}

/** The turns under one account. `before_attempt` holds the turns that have
 *  not named a runtime yet, and `unnamed_account` those whose runtime neither
 *  read holds. */
export type RunningAccountGroup =
  | {
      readonly kind: 'account'
      readonly account: string
      readonly turns: number
      readonly models: readonly RunningModelGroup[]
    }
  | { readonly kind: 'unnamed_account'; readonly turns: number; readonly models: readonly RunningModelGroup[] }
  | { readonly kind: 'before_attempt'; readonly turns: number; readonly rows: readonly RunningTurnRow[] }

function modelGroups(rows: readonly (RunningTurnRow & { readonly runtimeId: string })[]): readonly RunningModelGroup[] {
  const byModel = new Map<string, (RunningTurnRow & { readonly runtimeId: string })[]>()
  for (const row of rows) {
    const model = row.model ?? row.runtimeId
    byModel.set(model, [...(byModel.get(model) ?? []), row])
  }
  return [...byModel]
    .sort(([a], [b]) => a.localeCompare(b))
    .map(([model, held]) => ({
      model,
      runtimeIds: [...new Set(held.map((row) => row.runtimeId))].sort((a, b) => a.localeCompare(b)),
      rows: held,
    }))
}

/**
 * The rows under their accounts, accounts by name, then the unnamed ones,
 * then the turns before their first attempt. The rows keep the order they
 * came in, so a row moves only when its turn goes to another runtime.
 */
export function groupRunningTurns(rows: readonly RunningTurnRow[]): readonly RunningAccountGroup[] {
  const named = new Map<string, (RunningTurnRow & { readonly runtimeId: string })[]>()
  const unnamed: (RunningTurnRow & { readonly runtimeId: string })[] = []
  const beforeAttempt: RunningTurnRow[] = []
  for (const row of rows) {
    const { runtimeId, account } = row
    if (runtimeId === null) beforeAttempt.push(row)
    else if (account === null) unnamed.push({ ...row, runtimeId })
    else named.set(account, [...(named.get(account) ?? []), { ...row, runtimeId }])
  }
  return [
    ...[...named]
      .sort(([a], [b]) => a.localeCompare(b))
      .map(([account, held]) => ({ kind: 'account' as const, account, turns: held.length, models: modelGroups(held) })),
    ...(unnamed.length > 0
      ? [{ kind: 'unnamed_account' as const, turns: unnamed.length, models: modelGroups(unnamed) }]
      : []),
    ...(beforeAttempt.length > 0
      ? [{ kind: 'before_attempt' as const, turns: beforeAttempt.length, rows: beforeAttempt }]
      : []),
  ]
}

/** The head's counts: 「턴 a · 받는 중 b · 도구 c …」, each activity only
 *  when it is not zero. */
export function runningTurnsHead(view: RunningTurnsView): string {
  return [
    `턴 ${view.rows.length}`,
    ...RUNNING_ACTIVITIES.flatMap((activity) =>
      view.counts[activity] > 0 ? [`${RUNNING_ACTIVITY_LABEL[activity]} ${view.counts[activity]}`] : [],
    ),
  ].join(' · ')
}
