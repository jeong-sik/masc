/** Writes a new post. What was typed stays while the form is closed. */

import { useLayoutEffect, useRef, useState, type ChangeEvent, type FormEvent, type KeyboardEvent } from 'react'
import { graphql, useMutation } from 'react-relay'
import type { BoardPostComposerCreateMutation } from '../../../__generated__/BoardPostComposerCreateMutation.graphql'
import { AttachmentComposer } from '../../../components/attachments'
import { currentSessionEpoch, isEpochCurrent } from '../../../core/auth'
import { html } from '../../../lib/html'
import { isImeComposing } from '../../../lib/keyboard'
import { pushShellToast } from '../../../shell/shell-state'
import { useDraftAttachments } from './board-draft-attachments'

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

export function BoardPostComposer(props: {
  readonly open: boolean
  readonly onClose: () => void
  /** The Board has the post, or may have it. */
  readonly onPosted: () => void
}) {
  const [commit, sending] = useMutation<BoardPostComposerCreateMutation>(createMutation)
  const [title, setTitle] = useState('')
  const [hearth, setHearth] = useState('')
  const [body, setBody] = useState('')
  const [failure, setFailure] = useState<string | null>(null)
  const files = useDraftAttachments()
  // A reply belongs to the entire submitted draft. Editing any field, leaving
  // the screen or reopening the form ends that association, even on an undo.
  const submitted = useRef<symbol | null>(null)
  useLayoutEffect(() => () => { submitted.current = null }, [props.open, title, hearth, body, files.items])
  if (!props.open) return null
  const empty = title.trim() === '' || body.trim() === ''

  const send = (event: FormEvent | KeyboardEvent) => {
    event.preventDefault()
    if (sending) return
    const refusal = files.blocked ?? (empty ? '제목과 본문을 입력하세요.' : null)
    setFailure(refusal)
    if (refusal !== null) return
    const epoch = currentSessionEpoch()
    const request = Symbol()
    submitted.current = request
    const tell = (what: string) => {
      if (!isEpochCurrent(epoch)) return
      if (submitted.current === request) setFailure(what)
      else pushShellToast(what, 'error')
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
            if (submitted.current === request) {
              setTitle('')
              setHearth('')
              setBody('')
              files.clear()
              props.onClose()
            }
            pushShellToast('게시글을 작성했습니다.', 'success')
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
    <form className="kn-section kn-inset" onSubmit=${send}>
      <h2 className="kn-section-title">새 게시글 작성</h2>
      <input
        type="text"
        className="kn-input"
        required
        placeholder="제목"
        value=${title}
        onInput=${(event: ChangeEvent<HTMLInputElement>) => setTitle(event.currentTarget.value)}
      />
      <input
        type="text"
        className="kn-input"
        placeholder="Hearth / Sub-board (선택, 예: engineering)"
        value=${hearth}
        onInput=${(event: ChangeEvent<HTMLInputElement>) => setHearth(event.currentTarget.value)}
      />
      <${AttachmentComposer}
        items=${files.items}
        onChange=${files.setItems}
        disabled=${sending}
        triggerLabel="이미지 · 파일 첨부"
        onError=${setFailure}
      >
        <textarea
          className="kn-textarea"
          required
          placeholder="Markdown 본문 (필수 · 이미지 붙여넣기/드롭 지원 · ⌘↵ 게시)"
          value=${body}
          onInput=${(event: ChangeEvent<HTMLTextAreaElement>) => setBody(event.currentTarget.value)}
          onKeyDown=${(event: KeyboardEvent) => {
            if (event.key === 'Enter' && (event.metaKey || event.ctrlKey) && !isImeComposing(event)) send(event)
          }}
        />
      <//>
      ${failure && html`<div className="kn-notice kn-notice--err" role="alert">${failure}</div>`}
      <div className="kn-actions">
        <button type="submit" className="btn-primary" disabled=${sending || empty || files.blocked !== null}>게시</button>
        <button type="button" className="btn-ghost" onClick=${() => {
          files.clear()
          setFailure(null)
          props.onClose()
        }}>취소</button>
      </div>
    </form>
  `
}
