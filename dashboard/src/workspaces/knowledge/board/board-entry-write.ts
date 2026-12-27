/** A write can finish after another post has replaced its target on screen. */

import { effect } from '@preact/signals-react'
import { createContext, useContext } from 'react'
import { graphql, readInlineData } from 'relay-runtime'
import type { BoardEntryWrite_result$key } from '../../../__generated__/BoardEntryWrite_result.graphql'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../../core/auth'
import { apiErrorOf } from '../../../core/relay-environment'
import { shortIdentifier } from '../../../lib/short-id'
import { entityPath, ROUTE } from '../../../routes/paths'
import { routeAddress } from '../../../routes/router'
import { dismissShellToast, pushShellToast, shellToasts } from '../../../shell/shell-state'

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

// Board links use the identifiers shown on the post and its comments.
export const BoardPostId = createContext<string | null>(null)
export const BoardCommentId = createContext<string | null>(null)

export function useBoardWriteFeedback() {
  const postId = useContext(BoardPostId)
  const commentId = useContext(BoardCommentId)
  const epoch = currentSessionEpoch()
  if (postId === null) throw new Error('A Board write needs its post')

  const tellFailure = (what: string, why: string) => {
    if (!isEpochCurrent(epoch)) return
    const post = `글 ${shortIdentifier(postId)}`
    const target = commentId === null ? post : `${post} · 댓글 ${shortIdentifier(commentId)}`
    const address = routeAddress({
      path: entityPath(ROUTE.knowledgeBoard, postId),
      query: commentId === null ? {} : { comment: commentId },
    })
    const id = pushShellToast(`${target} · ${what} (${why})`, 'error', undefined, {
      label: commentId === null ? '글 새 탭에서 보기' : '댓글 새 탭에서 보기',
      // A draft belongs to the current pane. Leave it open and never repeat the write.
      run: () => {
        if (isEpochCurrent(epoch)) window.open(`#${address}`, '_blank', 'noopener,noreferrer')
      },
    })
    // Focus can keep a toast on screen beyond the session that received it.
    // Stop observing as soon as the toast is closed, evicted or expires.
    effect(function () {
      const visible = shellToasts.value.some(toast => toast.id === id)
      if (visible && sessionEpoch.value === epoch) return
      this.dispose()
      if (visible) dismissShellToast(id)
    })
  }

  const tellError = (what: string, error: unknown) => {
    const { kind, message } = apiErrorOf(error)
    if (kind !== 'epoch_stale') tellFailure(what, message)
  }

  const tellRefusal = (what: string, result: BoardEntryWrite_result$key) => {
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
  return { tellFailure, tellError, tellRefusal }
}
