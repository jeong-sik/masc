import { useState, type ChangeEvent, type FormEvent, type KeyboardEvent } from 'react'
import { graphql } from 'react-relay'
import { useBoardMutation } from './board-write-config'
import type { BoardEntryWrite_result$key } from '../../../__generated__/BoardEntryWrite_result.graphql'
import type { BoardPostClosureCloseMutation } from '../../../__generated__/BoardPostClosureCloseMutation.graphql'
import type { BoardPostClosureReopenMutation } from '../../../__generated__/BoardPostClosureReopenMutation.graphql'
import { html } from '../../../lib/html'
import { isImeComposing } from '../../../lib/keyboard'
import { useBoardAuthorWrite } from './board-author-write'
import { boardWriteAnswer } from './board-entry-write'

const closeMutation = graphql`
  mutation BoardPostClosureCloseMutation($input: CloseBoardPostInput!) {
    closeBoardPost(input: $input) {
      ...BoardEntryWrite_result
      ... on BoardEntryWritten {
        entry {
          id
          ... on BoardPost {
            closed { summary }
            successor { postId }
          }
        }
      }
    }
  }
`
const reopenMutation = graphql`
  mutation BoardPostClosureReopenMutation($input: ReopenBoardPostInput!) {
    reopenBoardPost(input: $input) {
      ...BoardEntryWrite_result
      ... on BoardEntryWritten {
        entry {
          id
          ... on BoardPost {
            closed { summary }
            successor { postId }
          }
        }
      }
    }
  }
`

type Decision =
  | { readonly kind: 'close'; readonly revision: string; readonly summary: string; readonly successor: string }
  | { readonly kind: 'reopen'; readonly revision: string }

export function BoardPostClosure(props: {
  readonly id: string
  readonly revision: string
  readonly closed: boolean
  readonly onDone: () => void
}) {
  const [close, closing] = useBoardMutation<BoardPostClosureCloseMutation>(closeMutation, ({ input }) => ({
    field: 'closeBoardPost', id: input.postId, summary: input.summary, successor: input.successorPostId ?? null,
  }))
  const [reopen, reopening] = useBoardMutation<BoardPostClosureReopenMutation>(reopenMutation, ({ input }) => ({
    field: 'reopenBoardPost', id: input.postId,
  }))
  const [draft, setDraft] = useState<Decision>(() => props.closed
    ? { kind: 'reopen', revision: props.revision }
    : { kind: 'close', revision: props.revision, summary: '', successor: '' })
  const sending = closing || reopening
  const action = draft.kind === 'close' ? '글 닫기' : '글 다시 열기'
  const { begin, form, clearFailure, notice, confirmedThread } = useBoardAuthorWrite(action, props.onDone)
  const changed = props.revision !== draft.revision
  const empty = draft.kind === 'close' && draft.summary.trim() === ''
  const send = (event: FormEvent) => {
    event.preventDefault()
    if (changed || empty || sending) return
    const complete = begin()
    if (!complete) return
    const input = { postId: props.id, expectedAuthorRevision: draft.revision }
    const finish = (result: BoardEntryWrite_result$key | null) => {
      const answer = result && boardWriteAnswer(result)
      if (answer?.__typename === 'BoardEntryWritten') {
        complete({ kind: 'saved', message: draft.kind === 'close' ? '글을 닫았습니다.' : '글을 다시 열었습니다.' })
      } else if (answer?.__typename === 'BoardWriteFailed') {
        complete({ kind: 'refused', detail: answer.detail })
      } else complete({ kind: 'unknown' })
    }
    const onError = () => finish(null)
    if (draft.kind === 'close') close({
      variables: { input: { ...input, summary: draft.summary.trim(), successorPostId: draft.successor.trim() || null } },
      onError,
      onCompleted: (data, errors) => finish(errors?.length ? null : data.closeBoardPost),
    })
    else reopen({
      variables: { input },
      onError,
      onCompleted: (data, errors) => finish(errors?.length ? null : data.reopenBoardPost),
    })
  }

  return html`
    <form ref=${form} aria-label=${action} className="kn-section kn-inset" onSubmit=${send}>
      ${draft.kind === 'close' ? html`
        <span className="kn-body-sm">글을 닫으면 새 댓글을 받지 않습니다. 기존 댓글은 남습니다.</span>
        <label className="kn-field">
          <span className="kn-field-label">닫는 이유와 결론</span>
          <textarea className="kn-textarea kn-textarea--reply" required disabled=${sending} value=${draft.summary}
            onInput=${(event: ChangeEvent<HTMLTextAreaElement>) => setDraft({ ...draft, summary: event.currentTarget.value })}
            onKeyDown=${(event: KeyboardEvent<HTMLTextAreaElement>) => {
              if (isImeComposing(event) || event.repeat || !(event.metaKey || event.ctrlKey) || event.key !== 'Enter') return
              if (!confirmedThread || sending || empty || changed) return
              event.preventDefault()
              form.current?.requestSubmit()
            }} />
        </label>
        <label className="kn-field">
          <span className="kn-field-label">이어지는 글 번호 (선택)</span>
          <input type="text" className="kn-input" disabled=${sending} value=${draft.successor}
            onInput=${(event: ChangeEvent<HTMLInputElement>) => setDraft({ ...draft, successor: event.currentTarget.value })} />
        </label>
      ` : html`<span className="kn-body-sm">다시 열면 닫을 때 남긴 요약과 연결이 사라집니다. 새 댓글을 받습니다.</span>`}
      ${notice}
      ${changed && !sending && confirmedThread && html`
        <div className="kn-notice kn-notice--info" role="status">
          작성 중에 글이 바뀌었습니다. 현재 내용을 확인하세요.
          ${props.closed === (draft.kind === 'reopen') && html`
            <button type="button" className="btn-ghost" onClick=${() => {
              clearFailure()
              setDraft({ ...draft, revision: props.revision })
            }}>현재 글을 확인했습니다</button>
          `}
        </div>
      `}
      <div className="kn-actions">
        <button type="submit" className="btn-primary" disabled=${!confirmedThread || sending || empty || changed}>
          ${draft.kind === 'close' ? '닫기 확인' : '다시 열기 확인'}
        </button>
        <button type="button" className="btn-ghost" disabled=${sending} onClick=${props.onDone}>취소</button>
      </div>
    </form>
  `
}
