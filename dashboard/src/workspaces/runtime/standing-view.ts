/**
 * How Quotas words the standing the server gives a runtime or an account
 * (RFC quotas-says-who-works-what-is-usable-and-when-limits-free, D2, D4, D8).
 *
 * The server decides every state with one proven function. This module
 * names the state, groups the accounts by it, and counts the Keepers whose
 * lane holds no verified account. It decides no state of its own.
 */

import { formatPastInstant, formatQuotaInstant } from './quotas-freshness'
import type {
  ProviderUsageScope,
  RuntimeAssignment,
  RuntimeExactLane,
  RuntimeExactLanes,
  RuntimeLaneSnapshot,
  RuntimeLastSuccess,
  RuntimeResolvedPayload,
  RuntimeStanding,
  StandingCause,
  StandingState,
} from './types'

/** Whether the server's standing holds the calls of a runtime or an account
 *  back. A blocked or deferred one is still called when a lane has no other
 *  candidate (D2), so this is not whether it can be called. */
export function holdsCallsBack(standing: RuntimeStanding): boolean {
  switch (standing.state) {
    case 'blocked_account':
    case 'deferred':
    case 'blocked':
      return true
    case 'verified':
    case 'unverified':
      return false
  }
}

export function standingStateLabel(state: StandingState): string {
  switch (state) {
    case 'blocked_account':
      return '막힘 (계정)'
    case 'deferred':
      return '뒤로 밀림'
    case 'blocked':
      return '막힘'
    case 'verified':
      return '확인됨'
    case 'unverified':
      return '성공 기록 없음'
  }
}

/** The provider stated no reason for refusing every request, so a refusal on
 *  a blocked account is never relabeled as a credential or a payment. */
export function standingCauseLabel(cause: StandingCause, state: StandingState): string {
  switch (cause) {
    case 'rate':
      return '분당·동시성'
    case 'window':
      return '사용 창'
    case 'payment':
      return '결제'
    case 'credential':
      return '인증'
    case 'provider':
      return '제공사 오류'
    case 'connection':
      return '연결'
    case 'request':
      return state === 'blocked_account' ? '모든 요청 거절' : '요청 거절'
    case 'key_missing':
      return '키 없음'
  }
}

/** Who set the time a deferral ends: the provider's stated reset or
 *  Retry-After, or MASC's own wait after a 429 that stated none. */
function untilByLabel(untilBy: 'provider' | 'masc'): string {
  switch (untilBy) {
    case 'provider':
      return '제공사가 밝힌 시각'
    case 'masc':
      return 'MASC 가 정한 시각'
  }
}

/** A standing in a pill or a table cell: the state, and the cause of a
 *  block or a deferral. An account block names its cause alone. */
export function standingShortLabel(standing: RuntimeStanding): string {
  const cause = standing.cause === null ? null : standingCauseLabel(standing.cause, standing.state)
  switch (standing.state) {
    case 'blocked_account':
      return cause ?? standingStateLabel(standing.state)
    case 'deferred':
    case 'blocked':
      return cause === null ? standingStateLabel(standing.state) : `${standingStateLabel(standing.state)} · ${cause}`
    case 'verified':
    case 'unverified':
      return standingStateLabel(standing.state)
  }
}

/** A held-back standing as a small badge next to a runtime: its short label,
 *  and whether the hold waits on a fix (a block) or ends on its own (a
 *  deferral). A verified or unverified runtime carries none. */
export interface StandingBadge {
  readonly state: 'blocked_account' | 'deferred' | 'blocked'
  readonly label: string
  readonly tone: 'bad' | 'warn'
}

export function standingBadge(standing: RuntimeStanding): StandingBadge | null {
  switch (standing.state) {
    case 'blocked_account':
    case 'blocked':
      return { state: standing.state, label: standingShortLabel(standing), tone: 'bad' }
    case 'deferred':
      return { state: standing.state, label: standingShortLabel(standing), tone: 'warn' }
    case 'verified':
    case 'unverified':
      return null
  }
}

/** An account no runtime uses: the server sends it no standing (D4). */
export const NO_RUNTIME_LABEL = '런타임 없음'

/** The latest failed attempt among the runtimes `cause` holds, or null when
 *  none is noted. An account blocked through its runtimes names one of their
 *  causes, and a newer failure of another kind does not date it. Those causes,
 *  `connection` and `provider`, come only from a runtime's own failure and
 *  never from a rest, so comparing the cause is enough. */
export function latestFailureAt(
  cause: StandingCause | null,
  runtimes: readonly {
    readonly standing: RuntimeStanding
    readonly failed_attempt?: { readonly noted_at: number } | null
  }[],
): number | null {
  let latest: number | null = null
  for (const rt of runtimes) {
    if (rt.standing.cause !== cause) continue
    const at = rt.failed_attempt?.noted_at
    if (at !== undefined && (latest === null || at > latest)) latest = at
  }
  return latest
}

/** The latest answer among runtimes, or null when none answered. */
export function latestSuccessAt(runtimes: readonly { readonly last_success: RuntimeLastSuccess | null }[]): number | null {
  let latest: number | null = null
  for (const rt of runtimes) {
    if (rt.last_success !== null && (latest === null || rt.last_success.at > latest)) latest = rt.last_success.at
  }
  return latest
}

/** The moments kept beside a standing. Each is null when the server did not
 *  say. */
export interface StandingTimes {
  /** When the runtime, or the latest of the account's runtimes, last answered. */
  readonly lastSuccessAt: number | null
  /** When the failure that blocks a runtime was noted. */
  readonly failedAt: number | null
  /** When the account last said the cause that blocks it. */
  readonly accountFactAt: number | null
}

/** A standing as one sentence: its state, then what follows it. */
export function standingSentence(
  standing: RuntimeStanding,
  times: StandingTimes,
  nowUnix: number,
): string {
  const detail = standingDetail(standing, times, nowUnix)
  switch (standing.state) {
    case 'verified':
    case 'unverified':
      return detail
    case 'blocked_account':
    case 'deferred':
    case 'blocked':
      return `${standingStateLabel(standing.state)} · ${detail}`
  }
}

/** What a standing says after its state (D4, the screen column). */
export function standingDetail(
  standing: RuntimeStanding,
  times: StandingTimes,
  nowUnix: number,
): string {
  const cause = standing.cause === null ? null : standingCauseLabel(standing.cause, standing.state)
  switch (standing.state) {
    case 'blocked_account': {
      const parts = [cause ?? '원인 모름']
      if (times.accountFactAt !== null) parts.push(formatPastInstant(times.accountFactAt, nowUnix))
      if (standing.until !== null) parts.push(`다시 확인 ${formatQuotaInstant(standing.until, nowUnix)}`)
      return parts.join(' · ')
    }
    case 'deferred': {
      const parts = [cause ?? '원인 모름']
      if (standing.until !== null) {
        const by = standing.until_by === null ? '' : ` (${untilByLabel(standing.until_by)})`
        parts.push(`${formatQuotaInstant(standing.until, nowUnix)} 까지 다른 후보 먼저${by}`)
      }
      return parts.join(' · ')
    }
    case 'blocked': {
      const parts = [cause ?? '원인 모름']
      if (times.failedAt !== null) parts.push(formatPastInstant(times.failedAt, nowUnix))
      return parts.join(' · ')
    }
    case 'verified':
      return times.lastSuccessAt === null ? '확인됨' : `확인됨 ${formatPastInstant(times.lastSuccessAt, nowUnix)}`
    case 'unverified':
      return standingStateLabel(standing.state)
  }
}

/** The accounts of the now tab by standing (D8). Shown open: verified
 *  accounts and blocked ones. Folded, each on its own line: deferred
 *  accounts, with the earliest end, then unverified accounts, then accounts no
 *  lane uses. An account no lane uses goes to that last group whatever its
 *  standing: no Keeper calls it now. */
export interface AccountStandingGroups<T> {
  readonly verified: readonly T[]
  readonly blocked: readonly T[]
  readonly deferred: readonly T[]
  /** The earliest end among the deferred accounts; null when none says. */
  readonly deferredSoonestUntil: number | null
  readonly unverified: readonly T[]
  readonly noLane: readonly T[]
}

/** The Exact lanes the document names; an unread registry names none, and
 *  the screen says so where it counts lanes (D12). */
export function readExactLanes(exactLanes: RuntimeExactLanes): readonly RuntimeExactLane[] {
  switch (exactLanes.state) {
    case 'read':
      return exactLanes.lanes
    case 'unavailable':
      return []
  }
}

/** The runtimes of every lane of the runtime document: those a Keeper's
 *  assignment makes on its own and the Exact lanes included (D12). */
export function laneRuntimeIds(resolved: RuntimeResolvedPayload): ReadonlySet<string> {
  return new Set([
    ...resolved.lanes.flatMap((lane) => lane.runtime_ids),
    ...readExactLanes(resolved.exact_lanes).flatMap((lane) => lane.runtime_ids),
  ])
}

/** How {@link groupAccountsByStanding} reads an account: the server's
 *  standing, and whether a lane holds one of its runtimes. Quotas · 지금 and
 *  Pulse's line read accounts with it, so both count the same ones (D8, D10). */
export function accountStandingRead(
  scope: ProviderUsageScope,
  laneIds: ReadonlySet<string>,
): { readonly standing: RuntimeStanding | null; readonly inLane: boolean } {
  return { standing: scope.standing, inLane: scope.runtime_ids.some((id) => laneIds.has(id)) }
}

export function groupAccountsByStanding<T>(
  accounts: readonly T[],
  read: (account: T) => { readonly standing: RuntimeStanding | null; readonly inLane: boolean },
): AccountStandingGroups<T> {
  const verified: T[] = []
  const blocked: T[] = []
  const deferred: T[] = []
  const unverified: T[] = []
  const noLane: T[] = []
  let deferredSoonestUntil: number | null = null
  for (const account of accounts) {
    const { standing, inLane } = read(account)
    if (standing === null || !inLane) {
      noLane.push(account)
      continue
    }
    switch (standing.state) {
      case 'verified':
        verified.push(account)
        break
      case 'blocked_account':
      case 'blocked':
        blocked.push(account)
        break
      case 'deferred':
        deferred.push(account)
        if (standing.until !== null && (deferredSoonestUntil === null || standing.until < deferredSoonestUntil)) {
          deferredSoonestUntil = standing.until
        }
        break
      case 'unverified':
        unverified.push(account)
        break
    }
  }
  return { verified, blocked, deferred, deferredSoonestUntil, unverified, noLane }
}

/** The Keepers whose assigned lane holds no verified account (D2), in name
 *  order. A deferred or blocked runtime is still called when its lane has no
 *  other candidate, so these Keepers are not ones that cannot work. A Keeper
 *  whose assignment names no lane has no account in a lane either. */
export function keepersWithoutVerifiedAccount(
  assignments: readonly RuntimeAssignment[],
  lanes: readonly RuntimeLaneSnapshot[],
  accounts: readonly ProviderUsageScope[],
): readonly string[] {
  const laneById = new Map(lanes.map((lane) => [lane.id, lane]))
  const verifiedRuntimeIds = verifiedAccountRuntimeIds(accounts)
  return assignments
    .filter((assignment) => {
      const target = assignment.resolved
      const lane = target.kind === 'lane' && target.id !== null ? laneById.get(target.id) : undefined
      return !(lane?.runtime_ids.some((id) => verifiedRuntimeIds.has(id)) ?? false)
    })
    .map((assignment) => assignment.keeper)
    .sort((a, b) => a.localeCompare(b))
}

/** The Exact lanes with no runtime of a verified account (D12), in id order:
 *  the Keeper line's rule (D2) for the lanes the Librarian and the Verifier
 *  call through. A lane with no admitted runtime counts: nothing can answer
 *  it. */
export function exactLanesWithoutVerifiedAccount(
  lanes: readonly RuntimeExactLane[],
  accounts: readonly ProviderUsageScope[],
): readonly string[] {
  const verifiedRuntimeIds = verifiedAccountRuntimeIds(accounts)
  return lanes
    .filter((lane) => !lane.runtime_ids.some((id) => verifiedRuntimeIds.has(id)))
    .map((lane) => lane.id)
    .sort((a, b) => a.localeCompare(b))
}

/** Every runtime id of the accounts the server holds verified: a verified
 *  account covers a lane through any of its runtimes. */
function verifiedAccountRuntimeIds(accounts: readonly ProviderUsageScope[]): ReadonlySet<string> {
  return new Set(accounts.flatMap((account) => (account.standing?.state === 'verified' ? account.runtime_ids : [])))
}
