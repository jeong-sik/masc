/** Pure optimistic-update and error-classification helpers for Board votes and reactions. */

import { isEpochCurrent } from '../../../core/auth'
import { apiErrorOf } from '../../../core/relay-environment'
import type { ApiError } from '../../../core/transport'

export type BoardEntryTypename = 'BoardPost' | 'BoardComment'

export function isBoardEntryTypename(typename: string): typename is BoardEntryTypename {
  return typename === 'BoardPost' || typename === 'BoardComment'
}

export type BoardMutationErrorOutcome =
  | { readonly kind: 'stale' }
  | { readonly kind: 'confirmed_rejection'; readonly error: ApiError }
  | { readonly kind: 'unknown_outcome'; readonly error: ApiError }

/**
 * Distinguishes confirmed pre-commit rejections (safe to roll back cleanly)
 * from unknown outcomes where the server may have already persisted the write
 * (must enter an explicit reconciling state and refetch authoritative state).
 */
export function classifyBoardMutationError(error: unknown, startEpoch: number): BoardMutationErrorOutcome {
  const apiError = apiErrorOf(error)
  if (apiError.kind === 'epoch_stale' || !isEpochCurrent(startEpoch)) {
    return { kind: 'stale' }
  }
  switch (apiError.kind) {
    case 'unauthorized':
    case 'forbidden':
    case 'csrf_rejected':
    case 'not_found':
    case 'conflict_cas':
    case 'validation':
      return { kind: 'confirmed_rejection', error: apiError }
    case 'server':
      // Typed GraphQL field/validation errors at HTTP 200 (distinct from HTTP 5xx
      // and `unreadable` write-receipt refusals) rejected the mutation before commit.
      if (apiError.code === 'graphql_error' && apiError.status === 200) {
        return { kind: 'confirmed_rejection', error: apiError }
      }
      return { kind: 'unknown_outcome', error: apiError }
    case 'network':
    case 'timeout':
    case 'decode':
    case 'aborted':
      return { kind: 'unknown_outcome', error: apiError }
  }
}

const VOTE_WORTH = { UP: 1, DOWN: -1, NONE: 0 } as const

export function nextOptimisticVoteCount(
  votes: number,
  currentVote: 'UP' | 'DOWN' | 'NONE' | '%future added value',
  direction: 'UP' | 'DOWN',
): number {
  const currentWorth = currentVote === 'UP'
    ? VOTE_WORTH.UP
    : currentVote === 'DOWN'
      ? VOTE_WORTH.DOWN
      : VOTE_WORTH.NONE
  return votes + VOTE_WORTH[direction] - currentWorth
}

export interface OptimisticReactionSummary {
  readonly emoji: string
  readonly count: number
  readonly reacted: boolean
}

export function nextOptimisticReactions(
  reactions: readonly OptimisticReactionSummary[],
  supportedReactionEmojis: readonly string[],
  emoji: string,
  active: boolean,
): OptimisticReactionSummary[] {
  const byEmoji = new Map<string, OptimisticReactionSummary>()
  for (const item of reactions) {
    byEmoji.set(item.emoji, { ...item })
  }
  const existing = byEmoji.get(emoji)
  if (active) {
    if (existing === undefined) {
      byEmoji.set(emoji, { emoji, count: 1, reacted: true })
    } else if (!existing.reacted) {
      byEmoji.set(emoji, { emoji, count: existing.count + 1, reacted: true })
    }
  } else if (existing !== undefined && existing.reacted) {
    if (existing.count > 1) {
      byEmoji.set(emoji, { emoji, count: existing.count - 1, reacted: false })
    } else {
      byEmoji.delete(emoji)
    }
  }
  const ordered: OptimisticReactionSummary[] = []
  const placed = new Set<string>()
  for (const supported of supportedReactionEmojis) {
    const item = byEmoji.get(supported)
    if (item !== undefined && item.count > 0) {
      ordered.push(item)
      placed.add(supported)
    }
  }
  for (const item of byEmoji.values()) {
    if (!placed.has(item.emoji) && item.count > 0) {
      ordered.push(item)
    }
  }
  return ordered
}
