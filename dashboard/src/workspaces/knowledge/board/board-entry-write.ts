/** A write can finish after another post has replaced its target on screen. */

import { createContext, useContext } from 'react'
import { graphql, readInlineData } from 'relay-runtime'
import type { BoardEntryWrite_result$key } from '../../../__generated__/BoardEntryWrite_result.graphql'
import { currentSessionEpoch, isEpochCurrent } from '../../../core/auth'
import { apiErrorOf } from '../../../core/relay-environment'
import type { ApiError } from '../../../core/transport'
import { shortIdentifier } from '../../../lib/short-id'
import { entityPath, ROUTE } from '../../../routes/paths'
import { tellWriteResult } from '../write-feedback'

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

export function boardWriteAnswer(result: BoardEntryWrite_result$key) {
  return readInlineData(resultFragment, result)
}

// Board links use the identifiers shown on the post and its comments.
export const BoardPostWrite = createContext<{
  readonly postId: string
  readonly confirmedThread: boolean
  readonly confirmedReadStartedAt: number | null
  readonly onChange: () => void
  readonly onUncertain: (postId: string) => void | Promise<void>
} | null>(null)
export const BoardCommentId = createContext<string | null>(null)

export function useBoardWriteFeedback() {
  const scope = useContext(BoardPostWrite)
  const commentId = useContext(BoardCommentId)
  const epoch = currentSessionEpoch()
  if (scope === null) throw new Error('A Board write needs its post')
  const { postId, confirmedThread, confirmedReadStartedAt, onChange, onUncertain } = scope

  const tellFailureAt = (startEpoch: number, what: string, why: string) => {
    if (!isEpochCurrent(startEpoch)) return
    const post = `글 ${shortIdentifier(postId)}`
    const target = commentId === null ? post : `${post} · 댓글 ${shortIdentifier(commentId)}`
    tellWriteResult(startEpoch, `${target} · ${what} (${why})`, 'error', {
      path: entityPath(ROUTE.knowledgeBoard, postId),
      query: commentId === null ? {} : { comment: commentId },
      label: commentId === null ? '글 새 탭에서 보기' : '댓글 새 탭에서 보기',
    })
  }

  const tellFailure = (what: string, why: string) => tellFailureAt(epoch, what, why)

  const tellError = (what: string, error: unknown) => {
    const { kind, message } = apiErrorOf(error)
    if (kind === 'epoch_stale' || !isEpochCurrent(epoch)) return
    tellFailureAt(epoch, what, message)
    void onUncertain(postId)
  }

  const tellUncertainError = async (startEpoch: number, what: string, error: ApiError): Promise<void> => {
    if (!isEpochCurrent(startEpoch)) return
    tellFailureAt(startEpoch, what, error.message)
    await Promise.resolve(onUncertain(postId))
  }

  const tellRefusalAt = (startEpoch: number, what: string, result: BoardEntryWrite_result$key, onWritten?: () => void) => {
    if (!isEpochCurrent(startEpoch)) return
    const answer = boardWriteAnswer(result)
    switch (answer.__typename) {
      case 'BoardEntryWritten':
        onWritten?.()
        return
      case 'BoardWriteFailed':
        tellFailureAt(startEpoch, what, answer.detail)
        return
      default: {
        const unnamed: '%other' = answer.__typename
        void unnamed
        tellFailureAt(startEpoch, what, '이 화면이 모르는 답입니다. 화면을 새로고침하세요.')
      }
    }
  }

  const tellRefusal = (what: string, result: BoardEntryWrite_result$key, onWritten?: () => void) =>
    tellRefusalAt(epoch, what, result, onWritten)

  const tellVote = (result: BoardEntryWrite_result$key) => tellRefusal('투표 실패', result, onChange)
  return {
    tellFailure,
    tellFailureAt,
    tellError,
    tellUncertainError,
    tellRefusal,
    tellRefusalAt,
    tellVote,
    onChange,
    confirmedThread,
    confirmedReadStartedAt,
    readAgain: () => { void onUncertain(postId) },
  }
}
