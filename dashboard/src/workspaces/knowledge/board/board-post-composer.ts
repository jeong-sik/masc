/** Writes a new post. What was typed stays while the form is closed. */

import { useRef, useState, type ChangeEvent, type FormEvent, type KeyboardEvent } from 'react'
import { graphql, useMutation } from 'react-relay'
import type { BoardPostComposerCreateMutation } from '../../../__generated__/BoardPostComposerCreateMutation.graphql'
import { AttachmentComposer, type AttachmentComposerProps } from '../../../components/attachments'
import { currentSessionEpoch, isEpochCurrent } from '../../../core/auth'
import { html } from '../../../lib/html'
import { isImeComposing } from '../../../lib/keyboard'
import { pushShellToast } from '../../../shell/shell-state'
import { useBoardDraft } from './board-draft'

const createMutation = graphql`
  mutation BoardPostComposerCreateMutation($input: CreateBoardPostInput!) {
    createBoardPost(input: $input) {
      __typename
      ... on BoardPostCreated {
        post {
          id
        }
      }
      ... on BoardPostCreationUnconfirmed {
        detail
      }
      ... on BoardWriteFailed {
        detail
      }
    }
  }
`

interface Draft {
  readonly title: string
  readonly destination: { readonly source: 'filter' | 'author', readonly hearth: string }
  readonly body: string
}

export function BoardPostComposer(props: {
  readonly openedAt: string | null
  readonly picked: string
  readonly destinations: string
  readonly onClose: () => void
  /** The Board has the post, or may have it. */
  readonly onPosted: () => void
}) {
  const [commit, sending] = useMutation<BoardPostComposerCreateMutation>(createMutation)
  const { draft, setDraft, files, revision } = useBoardDraft<Draft | null>(null, { open: props.openedAt !== null })
  const [failure, setFailure] = useState<string | null>(null)
  const form = useRef<HTMLFormElement>(null)
  if (props.openedAt === null) return null
  const initial: Draft = { title: '', destination: { source: 'filter', hearth: props.openedAt }, body: '' }
  // Erasing everything releases only an inherited destination. Choosing a
  // destination (even an empty one) is an edit in its own right.
  const resume = (now: Draft | null): Draft => {
    if (now === null) return initial
    if (now.destination.source === 'author' || now.title || now.body || files.items.length) return now
    return initial
  }
  const { title, destination: { hearth }, body } = resume(draft)
  const change = (part: Partial<Draft>) => setDraft((now) => ({ ...resume(now), ...part }))
  const choose = (value: string) => change({ destination: { source: 'author', hearth: value } })
  // Dropping a file can start a draft before either text field is touched.
  const changeFiles: AttachmentComposerProps['onChange'] = (update) => {
    if (form.current) setDraft(resume)
    files.setItems(update)
  }
  const empty = title.trim() === '' || body.trim() === ''

  const send = (event: FormEvent | KeyboardEvent) => {
    event.preventDefault()
    const submittedForm = form.current
    if (sending || !submittedForm || files.blocked) return
    setFailure(empty ? '제목과 본문을 입력하세요.' : null)
    if (empty) return
    const epoch = currentSessionEpoch()
    const submitted = revision.current
    const tell = (what: string) => {
      if (!isEpochCurrent(epoch)) return
      const told = revision.current === submitted ? what : `「${title.trim()}」 ${what}`
      if (form.current === submittedForm) setFailure(told)
      else pushShellToast(told, 'error')
    }
    commit({
      variables: {
        input: { title: title.trim(), body: body.trim(), hearth: hearth.trim() || null, attachmentIds: files.ids },
      },
      onError: (error) => tell(`게시글 작성 실패: ${error.message}`),
      onCompleted: ({ createBoardPost: answer }) => {
        if (!isEpochCurrent(epoch)) return
        switch (answer.__typename) {
          case 'BoardPostCreated':
            pushShellToast('게시글을 작성했습니다.', 'success')
            if (revision.current === submitted) {
              setDraft(null)
              files.clear()
              props.onClose()
            }
            props.onPosted()
            return
          case 'BoardPostCreationUnconfirmed':
            // The draft stays: whoever wrote it looks at the list first, because sending it again can post it twice.
            tell(`게시글이 올라갔는지 확인하지 못했습니다. 다시 보내기 전에 목록을 보세요. ${answer.detail}`)
            props.onPosted()
            return
          case 'BoardWriteFailed':
            tell(`게시글 작성 실패: ${answer.detail}`)
            return
          default: {
            const unnamed: '%other' = answer.__typename
            void unnamed
            tell('게시글이 올라갔는지 이 화면이 알 수 없습니다. 목록을 보세요.')
            props.onPosted()
          }
        }
      },
    })
  }

  return html`
    <form ref=${form} aria-label="새 게시글 작성" className="kn-section kn-inset" onSubmit=${send}>
      <h2 className="kn-section-title">새 게시글 작성</h2>
      <input
        type="text"
        className="kn-input"
        required
        placeholder="제목"
        value=${title}
        onInput=${(event: ChangeEvent<HTMLInputElement>) => change({ title: event.currentTarget.value })}
      />
      <label className="kn-field">
        <span className="kn-field-label">게시 위치</span>
        <input
          type="text"
          className="kn-input"
          list=${props.destinations}
          placeholder="Hearth / Sub-board (선택, 예: engineering)"
          value=${hearth}
          onInput=${(event: ChangeEvent<HTMLInputElement>) => choose(event.currentTarget.value)}
        />
      </label>
      ${props.picked !== '' && props.picked !== hearth.trim() && html`
        <div className="kn-actions">
          <span className="kn-body-sm">지금 보고 있는 게시판은 ${props.picked}입니다.</span>
          <button type="button" className="btn-ghost" onClick=${() => choose(props.picked)}>
            ${props.picked}에 게시하도록 변경
          </button>
        </div>
      `}
      <p className="kn-body-sm">이 작업공간의 구성원 모두가 읽을 수 있습니다. @로 지목해도 읽는 사람은 제한되지 않습니다.</p>
      <${AttachmentComposer}
        items=${files.items}
        onChange=${changeFiles}
        disabled=${sending}
        triggerLabel="이미지 · 파일 첨부"
        onError=${setFailure}
      >
        <textarea
          className="kn-textarea"
          required
          placeholder="Markdown 본문 (필수 · 이미지 붙여넣기/드롭 지원 · ⌘↵ 게시)"
          value=${body}
          onInput=${(event: ChangeEvent<HTMLTextAreaElement>) => change({ body: event.currentTarget.value })}
          onKeyDown=${(event: KeyboardEvent) => {
            if (event.key === 'Enter' && (event.metaKey || event.ctrlKey) && !isImeComposing(event)) send(event)
          }}
        />
      <//>
      ${failure && html`<div className="kn-notice kn-notice--err" role="alert">${failure}</div>`}
      <div className="kn-actions">
        <button type="submit" className="btn-primary" disabled=${sending || empty || files.blocked}>게시</button>
        <button type="button" className="btn-ghost" onClick=${() => {
          files.clear()
          if (title === '' && body === '') setDraft(null)
          setFailure(null)
          props.onClose()
        }}>취소</button>
      </div>
    </form>
  `
}
