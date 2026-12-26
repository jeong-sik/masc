/** Writes a comment under a post, or an answer to one of its comments. */

import { useEffect, useRef, useState, type ChangeEvent, type FormEvent, type KeyboardEvent } from 'react'
import { AttachmentComposer } from '../../../components/attachments'
import { currentSessionEpoch, isEpochCurrent } from '../../../core/auth'
import { html } from '../../../lib/html'
import { isImeComposing } from '../../../lib/keyboard'
import { pushShellToast } from '../../../shell/shell-state'
import type { WriteComment } from './board-comment-write'
import { useBoardDraft } from './board-draft'
import { tellError } from './board-entry-write'

export interface ReplyTarget {
  /** The comment's Node id. */
  readonly id: string
  readonly commentId: string
}

export function BoardCommentComposer(props: {
  readonly write: WriteComment
  /** A new object each time the reader asks to answer, so the field takes the focus each time. */
  readonly replyTo: ReplyTarget | null
  readonly onStopReply: (target: ReplyTarget) => void
}) {
  const { replyTo } = props
  const { draft: text, setDraft: setText, files, revision } = useBoardDraft('', { replyTo })
  const [sending, setSending] = useState(false)
  const [failure, setFailure] = useState<string | null>(null)
  const field = useRef<HTMLTextAreaElement>(null)

  useEffect(() => {
    if (replyTo === null) return
    field.current?.focus()
    field.current?.scrollIntoView?.({ block: 'nearest', behavior: 'smooth' })
  }, [replyTo])

  const empty = text.trim() === ''
  const send = async (event: FormEvent | KeyboardEvent) => {
    event.preventDefault()
    if (sending) return
    const refusal = files.blocked ?? (empty ? '댓글 본문을 입력하세요.' : null)
    setFailure(refusal)
    if (refusal !== null) return
    const submitted = revision.current
    const epoch = currentSessionEpoch()
    setSending(true)
    try {
      await props.write({ content: text.trim(), parentId: replyTo?.id ?? null, attachmentIds: files.ids })
      if (!isEpochCurrent(epoch)) return
      pushShellToast('댓글이 등록되었습니다.', 'success')
      if (revision.current === submitted) {
        setText('')
        files.clear()
        if (replyTo !== null) props.onStopReply(replyTo)
      }
    } catch (error) {
      if (!isEpochCurrent(epoch)) return
      if (field.current === null || revision.current !== submitted) tellError('댓글 작성 실패', error)
      else setFailure(`댓글 작성 실패: ${error instanceof Error ? error.message : String(error)}`)
    } finally {
      setSending(false)
    }
  }

  return html`
    <form className="kn-reply-form" onSubmit=${send}>
      ${replyTo && html`
        <div className="kn-notice kn-notice--info">
          댓글 <span className="mono">${replyTo.commentId}</span>에 답글 작성 중
          <button type="button" className="btn-ghost kn-btn-ml" onClick=${() => props.onStopReply(replyTo)}>취소</button>
        </div>
      `}
      ${failure && html`<div className="kn-notice kn-notice--err" role="alert">${failure}</div>`}
      <${AttachmentComposer}
        items=${files.items}
        onChange=${files.setItems}
        disabled=${sending}
        triggerLabel="댓글 파일 첨부"
        onError=${setFailure}
      >
        <textarea
          ref=${field}
          className="kn-textarea kn-textarea--reply"
          required
          placeholder="댓글 내용을 입력하세요 (필수 · Markdown · 이미지 붙여넣기/드롭 · ⌘↵ 등록)…"
          value=${text}
          onInput=${(event: ChangeEvent<HTMLTextAreaElement>) => setText(event.currentTarget.value)}
          onKeyDown=${(event: KeyboardEvent) => {
            if (event.key === 'Enter' && (event.metaKey || event.ctrlKey) && !isImeComposing(event)) void send(event)
          }}
        />
      <//>
      <div className="kn-actions">
        <button type="submit" className="btn-primary" disabled=${sending || empty || files.blocked !== null}>댓글 등록</button>
      </div>
    </form>
  `
}
