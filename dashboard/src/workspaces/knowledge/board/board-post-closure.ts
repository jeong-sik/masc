import { useRef, useState, type ChangeEvent, type FormEvent } from 'react'
import { graphql, useMutation } from 'react-relay'
import type { BoardEntryWrite_result$key } from '../../../__generated__/BoardEntryWrite_result.graphql'
import type { BoardPostClosureCloseMutation } from '../../../__generated__/BoardPostClosureCloseMutation.graphql'
import type { BoardPostClosureReopenMutation } from '../../../__generated__/BoardPostClosureReopenMutation.graphql'
import { currentSessionEpoch, isEpochCurrent } from '../../../core/auth'
import { html } from '../../../lib/html'
import { tellWriteResult } from '../write-feedback'
import { boardWriteAnswer, useBoardWriteFeedback } from './board-entry-write'

const closeMutation = graphql`
  mutation BoardPostClosureCloseMutation($input: CloseBoardPostInput!) {
    closeBoardPost(input: $input) {
      ...BoardEntryWrite_result
    }
  }
`
const reopenMutation = graphql`
  mutation BoardPostClosureReopenMutation($input: ReopenBoardPostInput!) {
    reopenBoardPost(input: $input) {
      ...BoardEntryWrite_result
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
}) {
  const [close, closing] = useMutation<BoardPostClosureCloseMutation>(closeMutation)
  const [reopen, reopening] = useMutation<BoardPostClosureReopenMutation>(reopenMutation)
  const { onChange, tellFailure } = useBoardWriteFeedback()
  const [draft, setDraft] = useState<Decision | null>(null)
  const [failure, setFailure] = useState<string | null>(null)
  const form = useRef<HTMLFormElement>(null)
  const busy = useRef(false)
  const sending = closing || reopening

  if (draft === null) return html`
    <div className="kn-actions">
      <button type="button" className="btn-ghost" onClick=${() => {
        setFailure(null)
        setDraft(props.closed
          ? { kind: 'reopen', revision: props.revision }
          : { kind: 'close', revision: props.revision, summary: '', successor: '' })
      }}>${props.closed ? '글 다시 열기' : '글 닫기'}</button>
    </div>
  `

  const action = draft.kind === 'close' ? '글 닫기' : '글 다시 열기'
  const changed = props.revision !== draft.revision
  const empty = draft.kind === 'close' && draft.summary.trim() === ''
  const send = (event: FormEvent) => {
    event.preventDefault()
    if (changed || empty || sending || busy.current) return
    busy.current = true
    const epoch = currentSessionEpoch()
    setFailure(null)
    const input = { postId: props.id, expectedAuthorRevision: draft.revision }
    const finish = (result: BoardEntryWrite_result$key | null) => {
      busy.current = false
      if (!isEpochCurrent(epoch)) return
      const answer = result && boardWriteAnswer(result)
      if (answer?.__typename === 'BoardEntryWritten') {
        if (form.current) tellWriteResult(epoch, draft.kind === 'close' ? '글을 닫았습니다.' : '글을 다시 열었습니다.', 'success')
        setDraft(null)
      } else {
        const reason = answer?.__typename === 'BoardWriteFailed'
          ? answer.detail
          : '저장 결과를 확인하지 못했습니다. 글을 다시 읽고 확인하세요.'
        if (form.current) setFailure(reason)
        else tellFailure(action, reason)
      }
      // The receipt confirms the write. Read back the summary, successor,
      // comment permissions and the list of unsuperseded posts together.
      onChange()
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
            onInput=${(event: ChangeEvent<HTMLTextAreaElement>) => setDraft({ ...draft, summary: event.currentTarget.value })} />
        </label>
        <label className="kn-field">
          <span className="kn-field-label">이어지는 글 번호 (선택)</span>
          <input type="text" className="kn-input" disabled=${sending} value=${draft.successor}
            onInput=${(event: ChangeEvent<HTMLInputElement>) => setDraft({ ...draft, successor: event.currentTarget.value })} />
        </label>
      ` : html`<span className="kn-body-sm">다시 열면 닫을 때 남긴 요약과 연결이 사라집니다. 새 댓글을 받습니다.</span>`}
      ${failure && html`
        <div className="kn-notice kn-notice--err" role="alert">
          ${failure}
          <button type="button" className="btn-ghost" onClick=${onChange}>글 다시 읽기</button>
        </div>
      `}
      ${changed && !sending && html`
        <div className="kn-notice kn-notice--info" role="status">
          작성 중에 글이 바뀌었습니다. 현재 내용을 확인하세요.
          ${props.closed === (draft.kind === 'reopen') && html`
            <button type="button" className="btn-ghost" onClick=${() => {
              setFailure(null)
              setDraft({ ...draft, revision: props.revision })
            }}>현재 글을 확인했습니다</button>
          `}
        </div>
      `}
      <div className="kn-actions">
        <button type="submit" className="btn-primary" disabled=${sending || empty || changed}>
          ${draft.kind === 'close' ? '닫기 확인' : '다시 열기 확인'}
        </button>
        <button type="button" className="btn-ghost" disabled=${sending} onClick=${() => setDraft(null)}>취소</button>
      </div>
    </form>
  `
}
