/** The votes of a post or a comment. */

import { graphql, useFragment, useMutation } from 'react-relay'
import type { BoardVotesCastMutation, BoardVoteDirection } from '../../../__generated__/BoardVotesCastMutation.graphql'
import type { BoardVotes_entry$key } from '../../../__generated__/BoardVotes_entry.graphql'
import { html } from '../../../lib/html'
import { useBoardWriteFeedback } from './board-entry-write'

const votesFragment = graphql`
  fragment BoardVotes_entry on BoardEntry {
    id
    votes
    currentVote
  }
`

const castMutation = graphql`
  mutation BoardVotesCastMutation($input: CastBoardVoteInput!) {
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

export function BoardVotes(props: {
  readonly entry: BoardVotes_entry$key
  readonly canVote: boolean
  /** Small buttons, for a comment. */
  readonly compact?: boolean
}) {
  const { id, votes, currentVote } = useFragment(votesFragment, props.entry)
  const [commit, voting] = useMutation<BoardVotesCastMutation>(castMutation)
  const { tellError, tellRefusal } = useBoardWriteFeedback()
  if (!props.canVote) return html`<span className="tnum">▲ ${votes}</span>`
  if (currentVote === null) {
    return html`<span className="tnum">▲ ${votes}</span> <span className="dtable-absent">내 투표를 읽지 못했습니다.</span>`
  }

  const vote = (direction: BoardVoteDirection) => commit({
    variables: { input: { targetId: id, direction } },
    onError: (error) => tellError('투표 실패', error),
    onCompleted: ({ castBoardVote }) => tellRefusal('투표 실패', castBoardVote),
  })
  const className = props.compact ? 'btn-ghost kn-btn-compact' : 'btn-ghost'
  return html`
    <button
      type="button"
      className=${className}
      aria-label=${`추천 ${votes}`}
      aria-pressed=${currentVote === 'UP'}
      disabled=${voting}
      onClick=${() => vote('UP')}
    >▲ ${votes}</button>
    <button
      type="button"
      className=${className}
      aria-label="비추천"
      aria-pressed=${currentVote === 'DOWN'}
      disabled=${voting}
      onClick=${() => vote('DOWN')}
    >▼</button>
  `
}
