/** What is said beside Board posts when the server could not read all of the Board's files. */

import type { BoardSource } from '../__generated__/BoardFeed_query.graphql'

function nameOf(source: BoardSource): string {
  switch (source) {
    case 'POSTS': return '글'
    case 'COMMENTS': return '댓글'
    case 'VOTES': return '투표'
    case 'REACTIONS': return '반응'
    default: {
      const unnamed: '%future added value' = source
      return unnamed
    }
  }
}

/** `null` when everything was read. */
export function unreadBoardNote(sources: readonly BoardSource[]): string | null {
  if (sources.length === 0) return null
  return `서버가 Board의 ${sources.map(nameOf).join('·')} 기록을 다 읽지 못했습니다. 빠진 글이 있거나 수와 순서가 맞지 않을 수 있습니다.`
}
