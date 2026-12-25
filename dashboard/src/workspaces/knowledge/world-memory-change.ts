/**
 * One recorded change, followed for as long as a reader keeps it picked.
 *
 * A pick is the change's number, and the change is asked for by that number. The period on screen usually has it too
 * and is shown first. A period that is read again can have let it go, because the change has grown older than the
 * period; the change's own answer is then in the Relay store already.
 */

import { useEffect, useMemo } from 'react'
import { graphql, useFragment } from 'react-relay'
import type { WorldMemoryChange_query$key } from '../../__generated__/WorldMemoryChange_query.graphql'
import { authSession, canAccessMemberWorkspace, sessionEpoch } from '../../core/auth'
import { answerRoot, storeReadOpening } from '../../core/relay-store-read'
import {
  buildWorldMemoryChronology,
  type WorldMemoryChronicleEvent, type WorldMemoryChronology, type WorldMemoryNow, type WorldMemoryRelationRevisionRef,
} from './world-memory-chronology-model'
import { worldMemoryChangeRead, type WorldMemoryChangeRead } from './world-memory-diff-reads'

const answerFragment = graphql`
  fragment WorldMemoryChange_query on Query {
    worldMemoryDiff(fromRev: $seq, toRev: $seq) {
      ... on WorldMemoryDiff @alias(as: "diff") {
        ...WorldMemoryChronologyModel_diff
      }
    }
  }
`

export interface WorldMemoryChangeRef extends WorldMemoryRelationRevisionRef {
  /** The version of the memory that the change wrote, where the pick names it (a link in a Keeper's answer). */
  readonly revision?: number
  /** The session it was picked in. Another session's store has none of these answers. */
  readonly epoch: number
}

export interface HeldWorldMemoryChange {
  readonly kind: 'held'
  readonly event: WorldMemoryChronicleEvent
  /** Why the read that answers for the change failed the last time. The change is then the one it gave before. */
  readonly refreshError: string | null
}

export type WorldMemoryChangeState = HeldWorldMemoryChange | { readonly kind: 'loading' | 'failed' | 'unavailable' }

export interface WorldMemoryChange {
  /** `null` while nothing is picked. */
  readonly state: WorldMemoryChangeState | null
  /** The read that answers for the change, when that is not the period on screen. */
  readonly read: WorldMemoryChangeRead | null
}

export function findWorldMemoryChange(
  chronology: WorldMemoryChronology | null,
  ref: WorldMemoryChangeRef,
): WorldMemoryChronicleEvent | undefined {
  return chronology?.events.find((event) => event.seq === ref.seq && event.factId === ref.factId
    && (ref.revision === undefined || (event.revision === ref.revision && event.kind !== 'retracted')))
}

/** Asks for a change in the press that picks it. A period that has it is not asked again. */
export function askWorldMemoryChange(ref: WorldMemoryChangeRef, onScreen: WorldMemoryChronology | null): void {
  if (!findWorldMemoryChange(onScreen, ref)) void worldMemoryChangeRead(ref.seq).refresh('manual')
}

function useChangeIn(
  read: WorldMemoryChangeRead | null, ref: WorldMemoryChangeRef | null, now: WorldMemoryNow,
): WorldMemoryChronicleEvent | undefined {
  const root: WorldMemoryChange_query$key | null = read === null ? null : answerRoot(read, storeReadOpening(read))
  const diff = useFragment(answerFragment, root)?.worldMemoryDiff.diff ?? null
  return useMemo(
    () => diff && ref ? findWorldMemoryChange(buildWorldMemoryChronology(diff, now), ref) : undefined,
    [diff, ref, now],
  )
}

/** What became of asking for a change that no answer holds. */
function missingChange(read: WorldMemoryChangeRead): WorldMemoryChangeState {
  const opening = storeReadOpening(read)
  switch (opening.kind) {
    case 'reading':
    case 'not_permitted':
      return { kind: 'loading' }
    case 'unreadable':
      return { kind: opening.read.kind === 'failed' ? 'failed' : 'unavailable' }
    case 'readable':
      return { kind: opening.refreshing ? 'loading' : opening.refreshError !== null ? 'failed' : 'unavailable' }
  }
}

function refreshErrorOf(read: WorldMemoryChangeRead): string | null {
  const opening = storeReadOpening(read)
  return opening.kind === 'readable' ? opening.refreshError : null
}

export function useWorldMemoryChange(
  picked: WorldMemoryChangeRef | null,
  onScreen: WorldMemoryChronology | null,
  now: WorldMemoryNow,
): WorldMemoryChange {
  const ref = picked?.epoch === sessionEpoch.value ? picked : null
  const shown = useMemo(() => ref ? findWorldMemoryChange(onScreen, ref) : undefined, [onScreen, ref])
  const own = ref === null ? null : worldMemoryChangeRead(ref.seq)
  const answered = useChangeIn(own, ref, now)
  const isShown = shown !== undefined
  useEffect(() => {
    if (own === null || !canAccessMemberWorkspace(authSession.peek())) return
    // While the period on screen has the change, one answer of its own is enough. Once the period has let it go it is
    // read again, or joins the read that the press started: the server leaves out a change that is private by now.
    if (!isShown || storeReadOpening(own).kind !== 'readable') void own.refresh('mount')
  }, [own, isShown])
  const read = isShown ? null : own
  const event = shown ?? answered
  if (event) return { state: { kind: 'held', event, refreshError: read && refreshErrorOf(read) }, read }
  return { state: read && missingChange(read), read }
}
