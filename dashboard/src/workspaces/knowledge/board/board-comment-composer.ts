/** Writes a comment under a post, or an answer to one of its comments. */

import { useEffect, useId, useRef, useState, type ChangeEvent, type FormEvent, type KeyboardEvent } from 'react'
import { AttachmentComposer } from '../../../components/attachments'
import { prefersReducedMotion } from '../../../components/common/pan-zoom'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../../core/auth'
import { html } from '../../../lib/html'
import { isImeComposing } from '../../../lib/keyboard'
import { pushShellToast } from '../../../shell/shell-state'
import type { WriteComment } from './board-comment-write'
import { useBoardDraft } from './board-draft'
import { useBoardWriteFeedback } from './board-entry-write'

export interface ReplyTarget {
  /** The comment's Node id. */
  readonly id: string
  readonly commentId: string
}

export function BoardCommentComposer(props: {
  readonly write: WriteComment | null
  readonly allowFiles: boolean
  /** A new object each time the reader asks to answer, so the field takes the focus each time. */
  readonly replyTo: ReplyTarget | null
  readonly onStopReply: (target: ReplyTarget) => void
}) {
  const { replyTo, write } = props
  const { tellError } = useBoardWriteFeedback()
  const epoch = sessionEpoch.value
  const errId = useId()
  const open = write !== null
  const { draft: text, setDraft: setText, files, revision } = useBoardDraft('', { open, replyTo })
  const [sending, setSending] = useState(false)
  const [failure, setFailure] = useState<string | null>(null)
  const [emptyInvalid, setEmptyInvalid] = useState(false)
  const sendingRef = useRef(false)
  const mountedRef = useRef(true)
  const field = useRef<HTMLTextAreaElement>(null)

  useEffect(() => {
    mountedRef.current = true
    return () => { mountedRef.current = false }
  }, [])

  useEffect(() => {
    sendingRef.current = false
    setSending(false)
    setEmptyInvalid(false)
  }, [epoch])

  useEffect(() => {
    if (!open || replyTo === null) return
    field.current?.focus()
    field.current?.scrollIntoView?.({ block: 'nearest', behavior: prefersReducedMotion() ? 'auto' : 'smooth' })
  }, [open, replyTo])

  if (!write) {
    if (text === '' && files.items.length === 0) return null
    return html`
      <div className="kn-reply-form">
        <div className="kn-notice kn-notice--info">다른 글로 이동하면 초안이 사라집니다. 필요한 내용을 복사하세요.</div>
        ${text !== '' && html`
          <textarea className="kn-textarea kn-textarea--reply" aria-label="댓글 초안" readOnly value=${text} />
        `}
        ${files.items.map(file => file.status === 'error'
          ? html`<span key=${file.localId} role="alert">${file.filename} · 업로드 실패</span>`
          : html`<span key=${file.localId}>${file.filename}</span>`)}
      </div>
    `
  }

  const empty = text.trim() === ''
  const send = async (event: FormEvent | KeyboardEvent) => {
    event.preventDefault()
    if (sendingRef.current || files.blocked || (!props.allowFiles && files.items.length > 0)) return
    if (empty) {
      setEmptyInvalid(true)
      setFailure('댓글 본문을 입력하세요.')
      return
    }
    setEmptyInvalid(false)
    setFailure(null)
    const submitted = revision.current
    const startEpoch = currentSessionEpoch()
    sendingRef.current = true
    setSending(true)
    try {
      await write({ content: text.trim(), parentId: replyTo?.id ?? null, attachmentIds: files.ids })
      if (!isEpochCurrent(startEpoch)) return
      pushShellToast('댓글이 등록되었습니다.', 'success')
      if (mountedRef.current && revision.current === submitted) {
        setText('')
        files.clear()
        if (replyTo !== null) props.onStopReply(replyTo)
      }
    } catch (error) {
      if (!isEpochCurrent(startEpoch)) return
      if (!mountedRef.current || field.current === null || revision.current !== submitted) tellError('댓글 작성 실패', error)
      else {
        setEmptyInvalid(false)
        setFailure(`댓글 작성 실패: ${error instanceof Error ? error.message : String(error)}`)
      }
    } finally {
      if (isEpochCurrent(startEpoch)) {
        sendingRef.current = false
        if (mountedRef.current) setSending(false)
      }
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
      ${failure && html`<div id=${errId} className="kn-notice kn-notice--err" role="alert">${failure}</div>`}
      <${AttachmentComposer}
        items=${files.items}
        onChange=${files.setItems}
        disabled=${sending || !props.allowFiles}
        showTrigger=${props.allowFiles}
        triggerLabel="댓글 파일 첨부"
        onError=${(message: string) => {
          setEmptyInvalid(false)
          setFailure(message)
        }}
      >
        <textarea
          ref=${field}
          className="kn-textarea kn-textarea--reply"
          aria-label="댓글 내용"
          aria-invalid=${emptyInvalid ? 'true' : undefined}
          aria-describedby=${failure ? errId : undefined}
          required
          placeholder=${props.allowFiles
            ? '댓글 내용을 입력하세요 (필수 · Markdown · 이미지 붙여넣기/드롭 · ⌘↵ 등록)…'
            : '댓글 내용을 입력하세요 (텍스트만 · ⌘↵ 등록)…'}
          value=${text}
          onInput=${(event: ChangeEvent<HTMLTextAreaElement>) => {
            setText(event.currentTarget.value)
            if (emptyInvalid) {
              setEmptyInvalid(false)
              setFailure(null)
            }
          }}
          onKeyDown=${(event: KeyboardEvent) => {
            if (event.key === 'Enter' && (event.metaKey || event.ctrlKey) && !isImeComposing(event) && !event.repeat) void send(event)
          }}
        />
      <//>
      <div className="kn-actions">
        <button type="submit" className="btn-primary" disabled=${sending || empty || files.blocked}>댓글 등록</button>
      </div>
    </form>
  `
}
