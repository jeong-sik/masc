import { createContext, useLayoutEffect, useMemo, useRef, useState } from 'react'
import { commitMutation, graphql } from 'relay-runtime'
import type { WorldReviewSaveMutation } from '../../../__generated__/WorldReviewSaveMutation.graphql'
import { DEFAULT_POST_TIMEOUT_MS } from '../../../config/constants'
import { authSession, canWriteWorkspaceContent, isEpochCurrent, sessionEpoch } from '../../../core/auth'
import { createRelayEnvironment } from '../../../core/relay-environment'
import { isWorldMemorySequence } from '../../../routes/world-memory-link'
import type { useWorldReader } from '../world-reader'
import type { RecordView } from './scene'
import type { LiveWorldProps } from './use-scene'

const mutation = graphql`
  mutation WorldReviewSaveMutation($scope: WorldMemoryReviewScope!, $seq: Int!, $version: String!,
    $decision: WorldMemoryReviewDecision!, $expectedChangeId: String) {
    saveWorldMemoryReview(scope: $scope, seq: $seq, version: $version, decision: $decision, expectedChangeId: $expectedChangeId) {
      outcome
      review { seq version decision generation changeId }
    }
  }
`

type ReceivedMark = NonNullable<LiveWorldProps['reviews']>[number]
export type Decision = 'UNREVIEWED' | 'CHECKED' | 'LATER'
type Mark = ReceivedMark & { readonly decision: Decision }
export type ReviewFilter = Decision | 'ALL'
type Problem = 'CONFLICT' | 'STALE' | 'UNAVAILABLE' | 'UNCERTAIN'
type Phase = 'saving' | Problem
const digest = /^[0-9a-f]{64}$/

function valid(mark: ReceivedMark): mark is Mark {
  return isWorldMemorySequence(mark.seq) && digest.test(mark.version)
    && (mark.generation === 0 ? mark.decision === 'UNREVIEWED' && mark.changeId === null
      : isWorldMemorySequence(mark.generation) && !!mark.changeId && digest.test(mark.changeId)
        && (mark.decision === 'CHECKED' || mark.decision === 'LATER' || mark.decision === 'UNREVIEWED'))
}

// An incomplete or ambiguous join cannot grant a first-write precondition.
function index(reviews: LiveWorldProps['reviews']) {
  const bySeq = new Map<number, Mark>()
  const seen = new Set<number>()
  for (const mark of reviews ?? []) {
    if (seen.has(mark.seq)) bySeq.delete(mark.seq)
    else if (valid(mark)) bySeq.set(mark.seq, mark)
    seen.add(mark.seq)
  }
  return bySeq
}

function write(mark: Mark, scope: 'CURRENT' | 'HISTORY', decision: Decision) {
  return new Promise<Mark | Problem>(resolve => {
    // Mutation variables and receipts should not enter a shared Relay store.
    commitMutation<WorldReviewSaveMutation>(createRelayEnvironment(), {
      mutation,
      variables: { scope, decision, seq: mark.seq, version: mark.version, expectedChangeId: mark.changeId },
      cacheConfig: { metadata: { timeoutMs: DEFAULT_POST_TIMEOUT_MS } },
      onCompleted(data, errors) {
        const result = data?.saveWorldMemoryReview
        if (!result || errors?.length) return resolve('UNCERTAIN')
        const { outcome, review } = result
        if (outcome === 'CONFLICT' || outcome === 'STALE' || outcome === 'UNAVAILABLE') return resolve(outcome)
        if (outcome === 'SAVED' && review && valid(review) && review.version === mark.version
          && review.seq === mark.seq && review.decision === decision && review.changeId !== mark.changeId
          && review.generation === mark.generation + 1) return resolve(review)
        resolve('UNCERTAIN')
      },
      onError() { resolve('UNCERTAIN') },
    })
  })
}

/** Per mounted account and workspace. Never turn a receipt into permission:
 * a row must still have a version in the active authorized projection. */
export function useWorldReviews({ reviews, scope, lastRead, onRefresh }: ReturnType<typeof useWorldReader>) {
  const enabled = canWriteWorkspaceContent(authSession.value)
  const epoch = sessionEpoch.value
  const active = useMemo(() => index(enabled ? reviews : null), [enabled, reviews])
  const [latest, setLatest] = useState(() => new Map<string, Mark>())
  const [phases, setPhases] = useState(() => new Map<string, Phase>())
  const writing = useRef(new Set<string>())

  // Current memory, a period and an exact link have different read caches.
  // A late read (or a late save receipt) cannot roll a newer decision back.
  function remember(marks: Iterable<Mark>) {
    const saved = Array.from(marks).filter(mark => mark.generation > 0)
    if (!saved.length) return
    setLatest(previous => {
      let next = previous
      for (const mark of saved) {
        if ((next.get(mark.version)?.generation ?? 0) >= mark.generation) continue
        if (next === previous) next = new Map(previous)
        next.set(mark.version, mark)
      }
      return next
    })
  }
  useLayoutEffect(() => remember(active.values()), [active])

  function lookup(row: RecordView) {
    const base = row.reviewSeq && active.get(row.reviewSeq)
    if (!base) return null
    const known = latest.get(base.version)
    const mark = known && known.generation > base.generation ? known : base
    const phase = phases.get(mark.version)
    return { mark, phase, decision: phase && phase !== 'saving' ? null : mark.decision }
  }

  async function save(row: RecordView, decision: Decision) {
    const entry = lookup(row)
    if (!entry || entry.phase || lastRead || !isEpochCurrent(epoch) || !canWriteWorkspaceContent(authSession.peek())) return
    const { mark } = entry
    const key = mark.version
    if (writing.current.has(key)) return
    writing.current.add(key)
    setPhases(previous => new Map(previous).set(key, 'saving'))
    const response = await write(mark, scope === 'current' ? 'CURRENT' : 'HISTORY', decision).catch(() => 'UNCERTAIN' as const)
    writing.current.delete(key)
    if (!isEpochCurrent(epoch)) return
    if (typeof response !== 'string') remember([response])
    setPhases(previous => {
      const next = new Map(previous)
      if (typeof response === 'string') next.set(key, response)
      else next.delete(key)
      return next
    })
  }

  async function refresh() {
    // Reconcile only failed writes already known when this explicit read
    // began. A pending save may finish after the server takes its snapshot.
    const fresh = await onRefresh()
    if (!fresh || !isEpochCurrent(epoch) || !phases.size) return
    const checked = index(fresh)
    setPhases(previous => {
      const next = new Map(previous)
      for (const { version } of checked.values()) {
        const then = phases.get(version)
        if (then && then !== 'saving' && then === previous.get(version)) next.delete(version)
      }
      return next
    })
  }

  return { enabled, available: reviews != null, refreshing: !!lastRead, lookup, save, refresh }
}

export const WorldReviews = createContext<ReturnType<typeof useWorldReviews> | null>(null)
