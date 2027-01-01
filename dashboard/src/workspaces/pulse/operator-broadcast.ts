import '../../styles/features/operator-broadcast.css'
import { html } from '../../lib/html'
import { isImeComposing, preventRepeatedEnter } from '../../lib/keyboard'
import {
  useEffect, useId, useLayoutEffect, useRef, useState,
  type KeyboardEvent as ReactKeyboardEvent, type MouseEvent as ReactMouseEvent, type SyntheticEvent,
} from 'react'
import { confirmOperatorBroadcast, previewOperatorBroadcast } from '../../api/operator-broadcast'
import type { BroadcastMentionRejectionReason, BroadcastPreview } from '../../api/schemas/operator-action'
import { DialogOverlay } from '../../components/common/dialog'
import { authSession, canAccessAdmin, currentSessionEpoch, sessionEpoch, type AuthSession } from '../../core/auth'

type BrowserSession = Extract<AuthSession, { readonly accountId: string }>
type Intent = 'preview' | 'confirm' | 'deny'
type BroadcastReceipt = { kind: 'recorded' | 'rejected' | 'unknown'; text: string }

const pendingCopy: Record<Intent, string> = {
  preview: '미리보기 준비 중…',
  confirm: '방송 전송 중…',
  deny: '미리보기 취소 중…',
}

const mentionRejectionCopy: Record<BroadcastMentionRejectionReason, string> = {
  target_not_configured: '해당 이름의 Keeper가 설정되어 있지 않습니다.',
  invalid_target: '멘션한 Keeper 이름이 올바르지 않습니다.',
  invalid_request: '멘션 요청 형식이 올바르지 않습니다.',
}

function canBroadcast(session: AuthSession): session is BrowserSession {
  return canAccessAdmin(session) && 'accountId' in session
}

export function OperatorBroadcast() {
  const session = authSession.value
  const epoch = sessionEpoch.value
  return canBroadcast(session)
    ? html`<${BroadcastControl} key=${epoch} session=${session} epoch=${epoch} />`
    : null
}

function BroadcastControl({ session, epoch }: { session: BrowserSession; epoch: number }) {
  const [open, setOpen] = useState(false)
  const [draft, setDraft] = useState('')
  const [preview, setPreview] = useState<BroadcastPreview | null>(null)
  const [pending, setPending] = useState<Intent | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [result, setResult] = useState<BroadcastReceipt | null>(null)
  const active = useRef<AbortController | null>(null)
  const textInput = useRef<HTMLTextAreaElement>(null)
  const previewText = useRef<HTMLParagraphElement>(null)
  const feedback = useRef<HTMLParagraphElement>(null)
  const titleId = useId()
  const descriptionId = useId()
  const messageId = useId()
  const message = draft.trim()
  const busy = pending !== null
  const notice = pending ? pendingCopy[pending] : error ?? result?.text

  useEffect(() => () => active.current?.abort(), [])
  useLayoutEffect(() => {
    // Disabling the submit button releases focus. Keep Tab inside the
    // dialog without landing on the next action or stealing a newer dialog.
    const target = notice ? feedback.current : preview ? previewText.current : null
    const owner = document.activeElement?.closest('[aria-modal="true"]')
    if (target && (!owner || owner.contains(target))) target.focus()
  }, [notice, preview])

  function ownsRequest() {
    const live = authSession.peek()
    return currentSessionEpoch() === epoch && canBroadcast(live)
      && live.accountId === session.accountId && live.workspaceId === session.workspaceId
  }

  async function act(intent: Intent) {
    if (active.current || result || !ownsRequest()) return
    const controller = new AbortController()
    active.current = controller
    setPending(intent)
    setError(null)
    const current = () => !controller.signal.aborted && ownsRequest()
    try {
      if (intent === 'preview') {
        if (!message || preview) return
        const response = await previewOperatorBroadcast(message, controller.signal)
        if (!response.ok) throw new Error('broadcast preview missing')
        const staged = response.value
        if (staged.preview.payload.message !== message) throw new Error('broadcast preview changed')
        if (current()) setPreview(staged)
      } else if (preview) {
        const receipt = await confirmOperatorBroadcast(preview, intent, controller.signal)
        if (!current()) return
        if (!receipt.ok) throw new Error('broadcast confirmation missing')
        const response = receipt.value
        if (response.decision === 'deny') {
          setPreview(null)
          setOpen(false)
          return
        }
        if (response.status === 'error') {
          const { mention, mention_delivery } = response.result.result
          const target = mention === null ? '멘션' : `@${mention} 멘션`
          setResult({
            kind: 'rejected',
            text: `방송이 저장됐습니다. ${target} 전달이 거절됐습니다. ${mentionRejectionCopy[mention_delivery.reason]}`,
          })
        } else {
          const saved = response.result.result
          const delivery = saved.workspace_only ? '작업공간에만 기록됐습니다.'
            : response.status === 'deferred' ? '멘션 전달은 대기 중입니다.'
            : saved.mention_delivery.kind === 'passive' ? '개별 멘션은 없습니다.'
            : '멘션 전달이 접수됐습니다.'
          setResult({ kind: 'recorded', text: `방송이 저장됐습니다. 기록 #${saved.seq} · ${delivery}` })
        }
        setDraft('')
      }
    } catch {
      if (!current()) return
      if (intent === 'confirm') {
        // The request can reach the server even if reading its receipt fails.
        // Keep the sent text visible and make the consumed token unavailable.
        setResult({
          kind: 'unknown',
          text: '전송 결과를 확인하지 못했습니다. 다시 보내기 전에 수신 Keeper의 대화를 확인하세요.',
        })
      } else if (intent === 'deny') {
        setResult({
          kind: 'unknown',
          text: '미리보기 취소 결과를 확인하지 못했습니다. 창을 닫을 수 있습니다.',
        })
      } else {
        setError('방송 미리보기를 불러오지 못했습니다. 내용을 확인한 뒤 다시 시도하세요.')
      }
    } finally {
      active.current = null
      if (current()) setPending(null)
    }
  }

  function close() {
    if (active.current) return
    if (preview && !result) {
      void act('deny')
      return
    }
    setOpen(false)
    setPreview(null)
    setError(null)
    setResult(null)
  }

  return html`
    <button type="button" className="btn-ghost" aria-haspopup="dialog"
      onKeyDown=${preventRepeatedEnter}
      onClick=${(event: SyntheticEvent<HTMLButtonElement>) => {
        event.currentTarget.focus({ preventScroll: true })
        setOpen(true)
      }}>Keeper 방송</button>
    ${open && html`
      <${DialogOverlay}
        labelledBy=${titleId}
        describedBy=${descriptionId}
        onClose=${close}
        initialFocusRef=${textInput}
        overlayClass="ap-modal-backdrop"
        panelClass="ap-modal-panel ap-modal-panel--lg"
      >
        <h2 id=${titleId} className="op-bcast-title">Keeper 방송</h2>
        <p id=${descriptionId} className="op-bcast-desc">이 작업 공간의 Keeper에게 운영자 이름으로 보냅니다.</p>
        ${preview ? html`
          ${!result && html`<p className="op-bcast-notice">보낼 내용</p>`}
          <p ref=${previewText} tabIndex=${-1} className=${result
            ? 'op-bcast-preview--sent'
            : 'op-bcast-preview'
          }>${preview.preview.payload.message}</p>
        ` : html`
          <label className="op-bcast-label" htmlFor=${messageId}>메시지</label>
          <textarea
            className="op-bcast-textarea"
            id=${messageId}
            ref=${textInput}
            rows=${4}
            onKeyDown=${(event: ReactKeyboardEvent<HTMLTextAreaElement>) => {
              preventRepeatedEnter(event)
              if (
                !isImeComposing(event)
                && !event.repeat
                && (event.metaKey || event.ctrlKey)
                && event.key === 'Enter'
                && !busy
                && message
              ) {
                event.preventDefault()
                void act('preview')
              }
            }}
            value=${draft}
            disabled=${busy}
            onInput=${(event: SyntheticEvent) => setDraft((event.currentTarget as HTMLTextAreaElement).value)}
          ></textarea>
        `}
        ${notice && html`
          <p ref=${feedback} tabIndex=${-1} className=${error ? 'op-bcast-notice ap-error' : 'op-bcast-notice'}
            role=${pending || result?.kind === 'recorded' ? 'status' : 'alert'}>${notice}</p>
        `}
        <div className="op-bcast-actions"
          aria-busy=${busy} onKeyDown=${preventRepeatedEnter}>
          <button type="button" className=${result ? 'btn-ghost op-bcast-close-full' : 'btn-ghost'}
            disabled=${busy} onClick=${close}>
            ${result ? '닫기' : '취소'}
          </button>
          ${!preview && !result && html`
            <button type="button" className="btn-primary op-bcast-preview-btn"
              disabled=${busy || !message} onClick=${() => void act('preview')}>미리보기</button>
          `}
          ${preview && !result && html`
            <button type="button" className="btn-primary op-bcast-confirm-btn"
              disabled=${busy} onClick=${(event: ReactMouseEvent) => {
                // The preview occupies a different column. Also ignore the
                // second click if a fast response arrives mid-double-click.
                if (event.detail <= 1) void act('confirm')
              }}>방송 보내기</button>
          `}
        </div>
      <//>
    `}
  `
}
