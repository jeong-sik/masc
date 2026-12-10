/**
 * Rows of the Keeper runtime picker (Keeper config tab,
 * `runtime.assignments.runtime`).
 *
 * The config schema's enum is the list of values the server accepts. This
 * module never adds a value to it or drops one: every choice lands in exactly
 * one of the lanes, an account's runtimes, or `unmatched`. The resolved
 * runtime document (GET /api/v1/runtime/resolved) only says which choice is a
 * declared lane, which is a runtime, and the standing the server gave each
 * runtime (RFC quotas-says-who-works-what-is-usable-and-when-limits-free D4).
 * A choice the document does not name keeps no standing; it is never shown as
 * usable.
 */

import { holdsCallsBack } from '../runtime/standing-view'
import type {
  RuntimeLaneOrder,
  RuntimeResolution,
  RuntimeResolvedPayload,
  RuntimeStanding,
  StandingState,
} from '../runtime/types'

export interface PickerRuntime {
  readonly id: string
  readonly model: string
  /** Provider display name: prose for people. */
  readonly provider: string
  readonly providerId: string
  readonly standing: RuntimeStanding
  readonly lastSuccessAt: number | null
  readonly failedAt: number | null
}

/** A lane candidate the document does not list as a runtime keeps its id. */
export type PickerCandidate =
  | { readonly kind: 'runtime'; readonly runtime: PickerRuntime }
  | { readonly kind: 'unknown'; readonly id: string }

export interface PickerLane {
  readonly id: string
  readonly order: RuntimeLaneOrder
  /** Head first, as declared. */
  readonly candidates: readonly PickerCandidate[]
}

export interface PickerAccount {
  readonly providerId: string
  readonly provider: string
  /** Verified, then unverified runtimes. */
  readonly open: readonly PickerRuntime[]
  /** Deferred, then blocked, then account-blocked runtimes. The screen folds them. */
  readonly heldBack: readonly PickerRuntime[]
}

export type PickerCurrent =
  | { readonly kind: 'none' }
  | { readonly kind: 'lane'; readonly lane: PickerLane }
  | { readonly kind: 'runtime'; readonly runtime: PickerRuntime }
  | { readonly kind: 'unmatched'; readonly id: string }

export type StandingCounts = Readonly<Record<StandingState, number>>

export interface RuntimePickerRows {
  readonly current: PickerCurrent
  readonly lanes: readonly PickerLane[]
  readonly accounts: readonly PickerAccount[]
  /** Choices the document names as neither a declared lane nor a runtime. */
  readonly unmatched: readonly string[]
  /** Runtimes the query kept, by standing. */
  readonly runtimeCounts: StandingCounts
}

const SHOWN_ORDER: readonly StandingState[] = ['verified', 'unverified', 'deferred', 'blocked', 'blocked_account']

function shownRank(state: StandingState): number {
  return SHOWN_ORDER.indexOf(state)
}

function pickerRuntime(rt: RuntimeResolution): PickerRuntime {
  return {
    id: rt.id,
    model: rt.model,
    provider: rt.provider,
    providerId: rt.provider_id,
    standing: rt.standing,
    lastSuccessAt: rt.last_success?.at ?? null,
    failedAt: rt.failed_attempt?.noted_at ?? null,
  }
}

function emptyCounts(): Record<StandingState, number> {
  return { verified: 0, unverified: 0, deferred: 0, blocked: 0, blocked_account: 0 }
}

function runtimeMatches(rt: PickerRuntime, needle: string): boolean {
  return [rt.id, rt.model, rt.provider, rt.providerId].some((text) => text.toLowerCase().includes(needle))
}

function laneMatches(lane: PickerLane, needle: string): boolean {
  if (lane.id.toLowerCase().includes(needle)) return true
  return lane.candidates.some((c) =>
    c.kind === 'runtime' ? runtimeMatches(c.runtime, needle) : c.id.toLowerCase().includes(needle))
}

export interface LaneOpenings {
  /** The first candidate whose standing does not hold calls back, with its
   *  1-based place in the declared order. */
  readonly first: { readonly position: number; readonly runtime: PickerRuntime } | null
  /** Candidates whose standing does not hold calls back. */
  readonly open: number
  /** Candidates the document does not name: no standing either way. */
  readonly unknown: number
}

/** What a lane's standings say, read in declared order. The standing does not
 *  say which candidate the Keeper walk calls next (lib/runtime/runtime_standing.mli),
 *  so this names the first one not held back, nothing more. */
export function laneOpenings(lane: PickerLane): LaneOpenings {
  let first: LaneOpenings['first'] = null
  let open = 0
  let unknown = 0
  lane.candidates.forEach((candidate, index) => {
    if (candidate.kind === 'unknown') {
      unknown += 1
      return
    }
    if (holdsCallsBack(candidate.runtime.standing)) return
    open += 1
    if (first === null) first = { position: index + 1, runtime: candidate.runtime }
  })
  return { first, open, unknown }
}

/** Splits the schema's choices into the picker's rows. `query` filters the
 *  lanes, the runtimes and the unmatched values by name; the current value is
 *  always shown. */
export function runtimePickerRows(
  choices: readonly string[],
  resolved: RuntimeResolvedPayload,
  current: string,
  query: string,
): RuntimePickerRows {
  const runtimes = new Map(resolved.runtimes.map((rt) => [rt.id, pickerRuntime(rt)] as const))
  const declaredLanes = new Map(
    resolved.lanes.filter((lane) => lane.declared).map((lane) => [lane.id, lane] as const),
  )

  const toLane = (id: string): PickerLane | null => {
    const lane = declaredLanes.get(id)
    if (lane === undefined) return null
    return {
      id,
      order: lane.order ?? 'fixed',
      candidates: lane.runtime_ids.map((rid): PickerCandidate => {
        const rt = runtimes.get(rid)
        return rt === undefined ? { kind: 'unknown', id: rid } : { kind: 'runtime', runtime: rt }
      }),
    }
  }

  // A declared lane wins over a runtime of the same name: the lane is what a
  // Keeper assigned to that name walks.
  const lanes: PickerLane[] = []
  const choiceRuntimes: PickerRuntime[] = []
  const unmatched: string[] = []
  for (const id of choices) {
    const lane = toLane(id)
    if (lane !== null) {
      lanes.push(lane)
      continue
    }
    const rt = runtimes.get(id)
    if (rt !== undefined) choiceRuntimes.push(rt)
    else unmatched.push(id)
  }

  const needle = query.trim().toLowerCase()
  const keptLanes = needle === '' ? lanes : lanes.filter((lane) => laneMatches(lane, needle))
  const keptRuntimes = needle === '' ? choiceRuntimes : choiceRuntimes.filter((rt) => runtimeMatches(rt, needle))
  const keptUnmatched = needle === '' ? unmatched : unmatched.filter((id) => id.toLowerCase().includes(needle))

  const runtimeCounts = emptyCounts()
  const byAccount = new Map<string, { provider: string; runtimes: PickerRuntime[] }>()
  for (const rt of keptRuntimes) {
    runtimeCounts[rt.standing.state] += 1
    const account = byAccount.get(rt.providerId)
    if (account === undefined) byAccount.set(rt.providerId, { provider: rt.provider, runtimes: [rt] })
    else account.runtimes.push(rt)
  }

  const accounts: PickerAccount[] = [...byAccount.entries()].map(([providerId, account]) => {
    // Array.prototype.sort is stable, so runtimes of one standing keep the
    // schema's order.
    const sorted = [...account.runtimes].sort((a, b) => shownRank(a.standing.state) - shownRank(b.standing.state))
    return {
      providerId,
      provider: account.provider,
      open: sorted.filter((rt) => !holdsCallsBack(rt.standing)),
      heldBack: sorted.filter((rt) => holdsCallsBack(rt.standing)),
    }
  })
  // An account that answered comes first, then one with runtimes not yet
  // called, then one whose runtimes are all held back.
  const accountRank = (account: PickerAccount): number => {
    if (account.open.some((rt) => rt.standing.state === 'verified')) return 0
    if (account.open.length > 0) return 1
    return 2
  }
  accounts.sort((a, b) => accountRank(a) - accountRank(b))

  const currentRow = ((): PickerCurrent => {
    if (current === '') return { kind: 'none' }
    const lane = toLane(current)
    if (lane !== null) return { kind: 'lane', lane }
    const rt = runtimes.get(current)
    if (rt !== undefined) return { kind: 'runtime', runtime: rt }
    return { kind: 'unmatched', id: current }
  })()

  return { current: currentRow, lanes: keptLanes, accounts, unmatched: keptUnmatched, runtimeCounts }
}
