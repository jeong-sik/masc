/** What a vote, a reaction and a pin say when the Board does not take them. */

import { createContext } from 'react'
import { graphql, readInlineData } from 'relay-runtime'
import type { BoardEntryWrite_result$key } from '../../../__generated__/BoardEntryWrite_result.graphql'
import { apiErrorOf } from '../../../core/relay-environment'
import { pushShellToast } from '../../../shell/shell-state'

const resultFragment = graphql`
  fragment BoardEntryWrite_result on BoardEntryWriteResult @inline {
    __typename
    ... on BoardEntryWritten {
      __typename
    }
    ... on BoardWriteFailed {
      detail
    }
  }
`

// These are the public ids used in Board links, not Relay's opaque node ids.
export const BoardPostId = createContext<string | null>(null)
export const BoardCommentId = createContext<string | null>(null)

export function tellFailure(what: string, why: string): void {
  pushShellToast(`${what}: ${why}`, 'error')
}

/** Tells of a write that ended without an answer, unless another account has signed in since. */
export function tellError(what: string, error: unknown): void {
  const { kind, message } = apiErrorOf(error)
  if (kind !== 'epoch_stale') tellFailure(what, message)
}

export function tellRefusal(what: string, result: BoardEntryWrite_result$key): void {
  const answer = readInlineData(resultFragment, result)
  switch (answer.__typename) {
    case 'BoardEntryWritten':
      return
    case 'BoardWriteFailed':
      tellFailure(what, answer.detail)
      return
    default: {
      const unnamed: '%other' = answer.__typename
      void unnamed
      tellFailure(what, '이 화면이 모르는 답입니다. 화면을 새로고침하세요.')
    }
  }
}
