import { useState, type ChangeEvent, type FormEvent, type KeyboardEvent } from 'react'
import { graphql } from 'react-relay'
import { useBoardMutation } from './board-write-config'
import type { BoardPostEditMutation } from '../../../__generated__/BoardPostEditMutation.graphql'
import { html } from '../../../lib/html'
import { isImeComposing } from '../../../lib/keyboard'
import { useBoardAuthorWrite } from './board-author-write'

const editMutation = graphql`
  mutation BoardPostEditMutation($input: EditBoardPostInput!) {
    editBoardPost(input: $input) {
      __typename
      ... on BoardPostEdited {
        post { id }
        unresolvedRecipients
      }
      ... on BoardWriteFailed { detail }
    }
  }
`

interface PostText {
  readonly title: string
  readonly body: string
}

interface Version extends PostText {
  readonly revision: string
}

interface Draft extends PostText {
  readonly base: Version
}

export function BoardPostEdit(props: {
  readonly id: string
  readonly current: Version
  readonly onDone: () => void
}) {
  const { current } = props
  const [draft, setDraft] = useState<Draft>(() => ({ base: current, title: current.title, body: current.body }))
  const [commit, sending] = useBoardMutation<BoardPostEditMutation>(editMutation, ({ input }) => ({
    field: 'editBoardPost', id: input.postId,
  }))
  const { begin, form, clearFailure, notice, confirmedThread } = useBoardAuthorWrite('글 수정', props.onDone)
  const changed = current.revision !== draft.base.revision
  const empty = draft.title.trim() === '' || draft.body.trim() === ''
  const same = draft.title === current.title && draft.body === current.body

  // The author chooses between competing edits to the same field. A field
  // they left untouched follows the other writer when they accept the read.
  const touched = (field: keyof PostText) => draft[field] !== draft.base[field]
  const conflict = (field: keyof PostText) => touched(field)
    && current[field] !== draft.base[field] && draft[field] !== current[field]
  const compare = (field: keyof PostText, label: string) => {
    if (current[field] === draft.base[field]) return null
    return html`
      <div className="kn-stack-1">
        <span className="kn-field-label">현재 저장된 ${label}</span>
        <div className="kn-diff-box" tabIndex=${0} role="group" aria-label=${`현재 저장된 ${label}`}><pre>${current[field]}</pre></div>
        ${conflict(field) ? html`
          <div className="kn-actions">
            <button type="button" className="btn-ghost" onClick=${() => setDraft({
              ...draft, [field]: current[field], base: { ...draft.base, [field]: current[field] },
            })}>저장된 ${label} 사용</button>
            <button type="button" className="btn-ghost" onClick=${() => setDraft({
              ...draft, base: { ...draft.base, [field]: current[field] },
            })}>내 ${label} 유지</button>
          </div>
        ` : html`<span className="kn-body-sm">저장된 ${label}을 반영합니다.</span>`}
      </div>
    `
  }
  const reconcile = () => {
    if (conflict('title') || conflict('body')) return
    clearFailure()
    setDraft({
      base: current,
      title: touched('title') ? draft.title : current.title,
      body: touched('body') ? draft.body : current.body,
    })
  }
  const send = (event: FormEvent) => {
    event.preventDefault()
    if (changed || same || empty || sending) return
    const complete = begin()
    if (!complete) return
    const onError = () => complete({ kind: 'unknown' })
    commit({
      variables: { input: {
        postId: props.id, expectedAuthorRevision: draft.base.revision, title: draft.title, body: draft.body,
      } },
      onError,
      onCompleted: (data, errors) => {
        if (errors?.length) return onError()
        const answer = data.editBoardPost
        switch (answer.__typename) {
          case 'BoardPostEdited': {
            if (answer.post.id !== props.id) return onError()
            const names = answer.unresolvedRecipients
            complete(names.length
              ? { kind: 'saved', warning: true, message: `글을 수정했습니다. 받는 사람을 찾지 못한 이름은 ${names.join(', ')}입니다.` }
              : { kind: 'saved', message: '글을 수정했습니다.' })
            return
          }
          case 'BoardWriteFailed':
            complete({ kind: 'refused', detail: answer.detail })
            return
          default: {
            const unnamed: '%other' = answer.__typename
            void unnamed
            return onError()
          }
        }
      },
    })
  }

  return html`
    <form ref=${form} aria-label="글 수정" className="kn-section kn-inset" onSubmit=${send}>
      <label className="kn-field">
        <span className="kn-field-label">제목 수정</span>
        <input type="text" className="kn-input" required disabled=${sending} value=${draft.title}
          onInput=${(event: ChangeEvent<HTMLInputElement>) => setDraft({ ...draft, title: event.currentTarget.value })} />
      </label>
      <label className="kn-field">
        <span className="kn-field-label">본문 수정</span>
        <textarea className="kn-textarea" required disabled=${sending} value=${draft.body}
          onInput=${(event: ChangeEvent<HTMLTextAreaElement>) => setDraft({ ...draft, body: event.currentTarget.value })}
          onKeyDown=${(event: KeyboardEvent<HTMLTextAreaElement>) => {
            if (isImeComposing(event) || event.repeat || !(event.metaKey || event.ctrlKey) || event.key !== 'Enter') return
            if (!confirmedThread || sending || changed || same || empty) return
            event.preventDefault()
            form.current?.requestSubmit()
          }} />
      </label>
      ${notice}
      ${changed && !sending && confirmedThread && html`
        <div className="kn-notice kn-notice--info kn-stack-1">
          <span role="status">수정 중에 글이 바뀌었습니다. 저장된 글과 수정본을 확인하세요.</span>
          ${compare('title', '제목')}
          ${compare('body', '본문')}
          <button type="button" className="btn-ghost" disabled=${conflict('title') || conflict('body')}
            onClick=${reconcile}>비교한 내용 반영</button>
        </div>
      `}
      <div className="kn-actions">
        <button type="submit" className="btn-primary" disabled=${!confirmedThread || sending || changed || same || empty}>수정 저장</button>
        <button type="button" className="btn-ghost" disabled=${sending} onClick=${props.onDone}>수정 취소</button>
      </div>
    </form>
  `
}
