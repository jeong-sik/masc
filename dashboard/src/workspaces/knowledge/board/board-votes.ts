/** The votes of a post or a comment. */

import { useEffect, useState } from 'react'
import { graphql, useFragment } from 'react-relay'
import { useBoardMutation } from './board-write-config'
import type { BoardVotesCastMutation } from '../../../__generated__/BoardVotesCastMutation.graphql'
import type { BoardVotes_entry$key } from '../../../__generated__/BoardVotes_entry.graphql'
import { authSession, currentSessionEpoch, isEpochCurrent } from '../../../core/auth'
import { html } from '../../../lib/html'
import { useBoardWriteFeedback } from './board-entry-write'
import {
  classifyBoardMutationError,
  isBoardEntryTypename,
  nextOptimisticVoteCount,
} from './board-optimistic'

const votesFragment = graphql`
  fragment BoardVotes_entry on BoardEntry {
    __typename
    id
    votes
    currentVote
  }
`

const castMutation = graphql`
  mutation BoardVotesCastMutation($input: CastBoardVoteInput!) @raw_response_type {
    castBoardVote(input: $input) {
      ...BoardEntryWrite_result
      ... on BoardEntryWritten {
        entry {
          ...BoardVotes_entry
        }
      }
    }
  }
`

interface ReconcilingVote {
  readonly direction: 'UP' | 'DOWN'
  readonly awaitingReread: boolean
}

export function BoardVotes(props: {
  readonly entry: BoardVotes_entry$key
  readonly author: string
  readonly canWrite: boolean
  /** Small buttons, for a comment. */
  readonly compact?: boolean
}) {
  const { __typename, id, votes, currentVote } = useFragment(votesFragment, props.entry)
  const [commit, voting] = useBoardMutation<BoardVotesCastMutation>(castMutation, ({ input }) => ({
    field: 'castBoardVote', id: input.targetId, direction: input.direction,
  }))
  const { tellFailureAt, tellRefusalAt, tellUncertainError, onChange, confirmedThread } = useBoardWriteFeedback()
  const [reconciling, setReconciling] = useState<ReconcilingVote | null>(null)
  const [entryId, setEntryId] = useState(id)
  if (entryId !== id) {
    setEntryId(id)
    if (reconciling !== null) setReconciling(null)
  }
  const isReconciling = reconciling !== null && (reconciling.awaitingReread || !confirmedThread)

  useEffect(() => {
    if (reconciling !== null && !reconciling.awaitingReread && confirmedThread) {
      setReconciling(null)
    }
  }, [reconciling, confirmedThread])

  // The Board compares the signed-in principal with each entry's author.
  // A comment can have a different author from its post.
  const session = authSession.value
  if (!props.canWrite || session.kind !== 'signed_in' || session.accountId === props.author) {
    return html`<span className="tnum">▲ ${votes}</span>`
  }
  if (currentVote == null) {
    return html`<span className="tnum">▲ ${votes}</span> <span className="dtable-absent">내 투표를 읽지 못했습니다.</span>`
  }

  const vote = (direction: 'UP' | 'DOWN') => {
    if (!confirmedThread || voting || isReconciling) return
    const startEpoch = currentSessionEpoch()
    const optimisticResponse = isBoardEntryTypename(__typename)
      ? {
          castBoardVote: {
            __typename: 'BoardEntryWritten' as const,
            __isBoardEntryWriteResult: 'BoardEntryWritten' as const,
            entry: {
              __typename,
              __isBoardEntry: __typename,
              id,
              votes: nextOptimisticVoteCount(votes, currentVote, direction),
              currentVote: direction,
            },
          },
        }
      : undefined
    commit({
      variables: { input: { targetId: id, direction } },
      optimisticResponse,
      onError: (error) => {
        const outcome = classifyBoardMutationError(error, startEpoch)
        if (outcome.kind === 'stale') return
        if (outcome.kind === 'confirmed_rejection') {
          tellFailureAt(startEpoch, '투표 실패', outcome.error.message)
          return
        }
        setReconciling({ direction, awaitingReread: true })
        void tellUncertainError(startEpoch, '투표 확인 필요', outcome.error).finally(() => {
          if (!isEpochCurrent(startEpoch)) return
          setReconciling((current) => current ? { ...current, awaitingReread: false } : null)
        })
      },
      onCompleted: ({ castBoardVote }) => {
        if (!isEpochCurrent(startEpoch)) return
        tellRefusalAt(startEpoch, '투표 실패', castBoardVote, onChange)
      },
    })
  }
  const disabled = !confirmedThread || voting || isReconciling
  const className = props.compact ? 'btn-ghost kn-btn-compact' : 'btn-ghost'
  return html`
    <button
      type="button"
      className=${className}
      aria-label=${`추천 ${votes}`}
      aria-pressed=${currentVote === 'UP'}
      aria-busy=${isReconciling || undefined}
      data-reconciling=${isReconciling ? 'true' : undefined}
      disabled=${disabled}
      onClick=${() => vote('UP')}
    >▲ ${votes}</button>
    <button
      type="button"
      className=${className}
      aria-label="비추천"
      aria-pressed=${currentVote === 'DOWN'}
      aria-busy=${isReconciling || undefined}
      data-reconciling=${isReconciling ? 'true' : undefined}
      disabled=${disabled}
      onClick=${() => vote('DOWN')}
    >▼</button>
    ${isReconciling && html`<span className="dtable-absent" role="status">확인 중</span>`}
  `
}
