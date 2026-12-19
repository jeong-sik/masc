/**
 * The turns running now, for the top of Quotas · 지금 (RFC
 * quotas-says-who-works-what-is-usable-and-when-limits-free, D2): one row per
 * open Keeper turn with what it is doing and when it last moved, under the
 * account and the model of the runtime its latest attempt went to.
 */

import { observedTurn, type FleetTurnPreviews } from '../keepers/fleet-turn-previews'
import type { KeeperActiveTurn, KeeperActiveTurnPreview, TurnActivity } from '../keepers/types'
import type { RuntimeResolution } from './types'
import { TURN_ACTIVITY_COPY } from '../../lib/copy'

/** What a turn is doing, in the order the head counts it. `unobserved` is a
 *  turn with no preview. */
export type RunningActivity = TurnActivity | 'unobserved'

export const RUNNING_ACTIVITIES: readonly RunningActivity[] = [
  'streaming',
  'tool',
  'waiting',
  'preparing',
  'failed',
  'unobserved',
]

/** The word for an activity, the one the Keeper chat uses for the same state. */
export function runningActivityLabel(activity: RunningActivity): string {
  switch (activity) {
    case 'streaming':
    case 'tool':
    case 'waiting':
    case 'preparing':
    case 'failed':
      return TURN_ACTIVITY_COPY[activity].ko
    case 'unobserved':
      return '활동 모름'
  }
}

/** A Keeper's row of the turns read. */
export interface KeeperTurnRead {
  readonly status: 'ok' | 'unavailable'
  readonly active: KeeperActiveTurn | null
}

/** The account a runtime sits under. `key` tells two accounts apart whatever
 *  they are called; `title` is the words the screen shows. */
export interface RunningAccount {
  readonly key: string
  readonly title: string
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
  readonly account: RunningAccount | null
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

// A turn the turns read lists and no preview has described is the only one
// whose activity is unknown.
function runningActivity(preview: KeeperActiveTurnPreview | null): RunningActivity {
  return preview === null ? 'unobserved' : preview.activity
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
 * account read still loading or failed, or a runtime no account lists. The
 * provider has a key of its own, so it never joins an account of the same name.
 */
export function runningTurnsView(
  turns: ReadonlyMap<string, KeeperTurnRead>,
  previews: FleetTurnPreviews,
  runtimes: ReadonlyMap<string, RuntimeResolution>,
  accountByRuntime: ReadonlyMap<string, RunningAccount>,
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
    const activity = runningActivity(preview)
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
            ?? (runtime === undefined
              ? null
              : { key: `provider:${runtime.provider_id}`, title: nonBlank(runtime.provider) ?? runtime.provider_id }),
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
  /** The runtimes those turns went to, by id. More than one when runtimes of
   *  one account ask the same model. */
  readonly runtimeIds: readonly string[]
  readonly rows: readonly RunningTurnRow[]
}

type NamedRow = RunningTurnRow & { readonly runtimeId: string }

/** The turns under one account, by the account's key. The last three kinds
 *  hold turns that sit under no account: `unnamed_account` those whose runtime
 *  neither read holds, `before_attempt` those with a preview that has named
 *  no runtime yet, and `runtime_unknown` those with no preview to say. */
export type RunningAccountGroup =
  | {
      readonly kind: 'account'
      readonly key: string
      readonly account: string
      readonly turns: number
      readonly models: readonly RunningModelGroup[]
    }
  | { readonly kind: 'unnamed_account'; readonly turns: number; readonly models: readonly RunningModelGroup[] }
  | { readonly kind: 'before_attempt'; readonly turns: number; readonly rows: readonly RunningTurnRow[] }
  | { readonly kind: 'runtime_unknown'; readonly turns: number; readonly rows: readonly RunningTurnRow[] }

function modelGroups(rows: readonly NamedRow[]): readonly RunningModelGroup[] {
  const byModel = new Map<string, NamedRow[]>()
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
 * The rows under their accounts: accounts by title, then the turns no account
 * holds, then the turns before their first attempt, then the turns with no
 * preview. Two accounts with one title stay two groups. Inside a model the
 * rows keep the order they came in.
 */
export function groupRunningTurns(rows: readonly RunningTurnRow[]): readonly RunningAccountGroup[] {
  const named = new Map<string, { readonly title: string; readonly rows: NamedRow[] }>()
  const unnamed: NamedRow[] = []
  const beforeAttempt: RunningTurnRow[] = []
  const runtimeUnknown: RunningTurnRow[] = []
  for (const row of rows) {
    const { runtimeId, account } = row
    if (runtimeId === null) (row.activity === 'unobserved' ? runtimeUnknown : beforeAttempt).push(row)
    else if (account === null) unnamed.push({ ...row, runtimeId })
    else {
      const held = named.get(account.key)
      if (held === undefined) named.set(account.key, { title: account.title, rows: [{ ...row, runtimeId }] })
      else held.rows.push({ ...row, runtimeId })
    }
  }
  return [
    ...[...named]
      .sort(([keyA, a], [keyB, b]) => a.title.localeCompare(b.title) || keyA.localeCompare(keyB))
      .map(([key, held]) => ({
        kind: 'account' as const,
        key,
        account: held.title,
        turns: held.rows.length,
        models: modelGroups(held.rows),
      })),
    ...(unnamed.length > 0
      ? [{ kind: 'unnamed_account' as const, turns: unnamed.length, models: modelGroups(unnamed) }]
      : []),
    ...(beforeAttempt.length > 0
      ? [{ kind: 'before_attempt' as const, turns: beforeAttempt.length, rows: beforeAttempt }]
      : []),
    ...(runtimeUnknown.length > 0
      ? [{ kind: 'runtime_unknown' as const, turns: runtimeUnknown.length, rows: runtimeUnknown }]
      : []),
  ]
}

/** The head's counts: 「턴 a · 응답 받는 중 b · 도구 실행 중 c …」, each activity only
 *  when it is not zero. */
export function runningTurnsHead(view: RunningTurnsView): string {
  return [
    `턴 ${view.rows.length}`,
    ...RUNNING_ACTIVITIES.flatMap((activity) =>
      view.counts[activity] > 0 ? [`${runningActivityLabel(activity)} ${view.counts[activity]}`] : [],
    ),
  ].join(' · ')
}
