/** What an administrator does with a post: keep it at the top, or take it off the Board. */

import { useEffect, useRef, type KeyboardEvent, type RefObject } from 'react'
import { graphql, useFragment } from 'react-relay'
import { useBoardMutation } from './board-write-config'
import type { BoardPostModerationDeleteMutation } from '../../../__generated__/BoardPostModerationDeleteMutation.graphql'
import type { BoardPostModerationPinMutation } from '../../../__generated__/BoardPostModerationPinMutation.graphql'
import type { BoardPostModeration_post$key } from '../../../__generated__/BoardPostModeration_post.graphql'
import { mutationOutbox } from '../../../core/mutation-outbox'
import { apiErrorOf } from '../../../core/relay-environment'
import { canRestoreFocus, deepestActiveElement } from '../../../lib/focus-scope'
import { html } from '../../../lib/html'
import { isDismissEscape, preventRepeatedEnter } from '../../../lib/keyboard'
import { err, ok } from '../../../lib/result'
import { pushShellToast } from '../../../shell/shell-state'
import { boardWriteAnswer, useBoardWriteFeedback } from './board-entry-write'

const moderationFragment = graphql`
  fragment BoardPostModeration_post on BoardPost {
    id
    pinned
  }
`

const pinMutation = graphql`
  mutation BoardPostModerationPinMutation($input: SetBoardPostPinnedInput!) {
    setBoardPostPinned(input: $input) {
      ...BoardEntryWrite_result
      ... on BoardEntryWritten {
        entry {
          ...BoardPostModeration_post @alias
        }
      }
    }
  }
`

const deleteMutation = graphql`
  mutation BoardPostModerationDeleteMutation($input: DeleteBoardPostInput!, $connections: [ID!]!) {
    deleteBoardPost(input: $input) {
      __typename
      ... on BoardPostDeleted {
        deletedId @deleteEdge(connections: $connections)
      }
      ... on BoardPostDeletionPending {
        goneId: deletedId @deleteEdge(connections: $connections)
        detail
      }
      ... on BoardWriteFailed {
        detail
      }
    }
  }
`

export function BoardPostModeration(props: {
  readonly post: BoardPostModeration_post$key
  /** The question before a deletion is on the screen. */
  readonly asking: boolean
  readonly askButton: RefObject<HTMLButtonElement | null>
  readonly onAsk: () => void
}) {
  const { id, pinned } = useFragment(moderationFragment, props.post)
  const [commit, pinning] = useBoardMutation<BoardPostModerationPinMutation>(pinMutation, ({ input }) => ({
    field: 'setBoardPostPinned', id: input.postId, pinned: input.pinned,
  }))
  const { tellError, tellFailure, tellRefusal, confirmedThread, confirmedReadStartedAt } = useBoardWriteFeedback()
  const observedRevision = `pinned:${String(pinned)}`

  // Subscribe to outbox state for this post's pin mutation so reconciling and
  // in-flight states render honestly across rapid clicks or transport drops.
  const outboxEntries = mutationOutbox.entries.value
  void outboxEntries
  const pinOutboxEntry = mutationOutbox.entryForTarget('board_pin', id)
  const pinInFlight = pinOutboxEntry?.state.kind === 'in_flight'
  const pinReconciling = pinOutboxEntry?.state.kind === 'reconciling'

  useEffect(() => {
    if (!confirmedThread || confirmedReadStartedAt === null) return
    mutationOutbox.reconcileByObservedRevision('board_pin', id, observedRevision, {
      authoritativeRead: true,
      readStartedAt: confirmedReadStartedAt,
    })
  }, [confirmedThread, confirmedReadStartedAt, id, observedRevision])

  const pin = () => {
    if (!confirmedThread || pinning || pinInFlight || pinReconciling) return
    const nextPinned = !pinned
    void mutationOutbox.submit<BoardPostModerationPinMutation['response']>(
      {
        domain: 'board_pin',
        actionKind: 'set_board_post_pinned',
        targetId: id,
        expectedRevision: observedRevision,
        payload: { postId: id, pinned: nextPinned },
        classifySuccess: ({ setBoardPostPinned }) => {
          const answer = boardWriteAnswer(setBoardPostPinned)
          switch (answer.__typename) {
            case 'BoardEntryWritten':
              return 'confirmed'
            case 'BoardWriteFailed':
              return {
                kind: 'rejected',
                error: {
                  kind: 'validation',
                  status: null,
                  code: 'board_write_failed',
                  message: answer.detail,
                  retryable: false,
                },
              }
            default:
              return {
                kind: 'reconciling',
                error: {
                  kind: 'decode',
                  status: null,
                  code: 'unknown_board_write_result',
                  message: '이 화면이 모르는 답입니다. 화면을 새로고침하세요.',
                  retryable: false,
                },
              }
          }
        },
      },
      () =>
        new Promise((resolve) => {
          commit({
            variables: { input: { postId: id, pinned: nextPinned } },
            onError: (error) => resolve(err(apiErrorOf(error))),
            onCompleted: (response) => resolve(ok(response)),
          })
        }),
    ).then((outcome) => {
      if (outcome.ok) {
        tellRefusal('고정 변경 실패', outcome.value.setBoardPostPinned)
        return
      }
      if (outcome.outcome === 'epoch_stale' || outcome.outcome === 'blocked_in_flight') return
      if (outcome.outcome === 'rejected' && outcome.error.code === 'board_write_failed') {
        tellFailure('고정 변경 실패', outcome.error.message)
        return
      }
      tellError('고정 변경 확인 필요', outcome.error.cause ?? new Error(outcome.error.message))
    })
  }

  return html`
    <button
      type="button"
      className="btn-ghost"
      disabled=${!confirmedThread || pinning || pinInFlight || pinReconciling}
      aria-busy=${pinning || pinInFlight || pinReconciling}
      data-reconciling=${pinReconciling ? 'true' : undefined}
      onClick=${pin}
    >${pinned ? '고정 해제' : '고정'}</button>
    <button ref=${props.askButton} type="button" className="kn-btn-danger" aria-expanded=${props.asking} onClick=${props.onAsk}>삭제</button>
  `
}

/** Deleting a post cannot be undone, so the button above only asks. */
export function BoardPostDeletion(props: {
  readonly post: BoardPostModeration_post$key
  /** The lists the post leaves. */
  readonly connections: readonly string[]
  readonly onCancel: () => void
  readonly onGone: () => void
}) {
  const { id } = useFragment(moderationFragment, props.post)
  const [commit, deleting] = useBoardMutation<BoardPostModerationDeleteMutation>(deleteMutation, ({ input }) => ({
    field: 'deleteBoardPost', id: input.postId,
  }))
  const { tellError, tellFailure, confirmedThread } = useBoardWriteFeedback()
  const dialogRef = useRef<HTMLDivElement>(null)
  const cancelBtnRef = useRef<HTMLButtonElement>(null)
  const wasDeletingRef = useRef(false)
  useEffect(() => {
    const wasDeleting = wasDeletingRef.current
    wasDeletingRef.current = deleting
    if (!wasDeleting || deleting) return
    const cancelBtn = cancelBtnRef.current
    if (!cancelBtn?.isConnected || cancelBtn.disabled) return
    const active = deepestActiveElement()
    const dialog = dialogRef.current
    if ((dialog !== null && active !== null && dialog.contains(active)) || canRestoreFocus(cancelBtn)) {
      cancelBtn.focus()
    }
  }, [deleting])
  const remove = () => commit({
    variables: { input: { postId: id }, connections: [...props.connections] },
    onError: (error) => tellError('게시글 삭제 확인 필요', error),
    onCompleted: ({ deleteBoardPost: answer }) => {
      switch (answer.__typename) {
        case 'BoardPostDeleted':
          pushShellToast('게시글을 삭제했습니다.', 'success')
          props.onGone()
          return
        case 'BoardPostDeletionPending':
          pushShellToast(`삭제를 요청했지만 아직 확정되지 않았습니다: ${answer.detail}`, 'warning')
          if (answer.goneId) props.onGone()
          return
        case 'BoardWriteFailed':
          tellFailure('게시글 삭제 실패', answer.detail)
          return
        default: {
          const unnamed: '%other' = answer.__typename
          void unnamed
          tellFailure('게시글 삭제 실패', '이 화면이 모르는 답입니다. 화면을 새로고침하세요.')
        }
      }
    },
  })
  return html`
    <div
      ref=${dialogRef}
      role="alertdialog"
      aria-label="게시글 삭제 확인"
      data-testid="board-delete-confirm"
      className="kn-notice kn-notice--err kn-delete-confirm"
      onKeyDown=${(event: KeyboardEvent) => {
        if (!isDismissEscape(event)) return
        event.preventDefault()
        event.stopPropagation()
        event.nativeEvent.stopPropagation()
        if (deleting) return
        props.onCancel()
      }}
    >
      <span>이 글을 지웁니다. 되돌릴 수 없습니다.</span>
      <div className="kn-actions">
        <button ref=${cancelBtnRef} type="button" className="btn-ghost" autoFocus=${true} disabled=${deleting} onClick=${props.onCancel}>취소</button>
        <button
          type="button"
          className="kn-btn-danger"
          disabled=${!confirmedThread || deleting}
          aria-busy=${deleting}
          onKeyDown=${preventRepeatedEnter}
          onClick=${remove}
        >삭제 확인</button>
      </div>
    </div>
  `
}
