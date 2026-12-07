import { html } from '../../lib/html'
import { useEffect, useId, useRef, useState, type SyntheticEvent } from 'react'
import { confirmOperatorBroadcast, previewOperatorBroadcast } from '../../api/operator-broadcast'
import type { BroadcastMentionRejectionReason } from '../../api/schemas/operator-action'
import { DialogOverlay } from '../../components/common/dialog'
import { authSession, canAccessAdmin, currentSessionEpoch, sessionEpoch, type AuthSession } from '../../core/auth'

type BrowserSession = Extract<AuthSession, { readonly accountId: string }>
type Preview = { token: string; message: string }
type Intent = 'preview' | 'confirm' | 'deny'
type BroadcastReceipt = { kind: 'recorded' | 'rejected' | 'unknown'; text: string }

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
  const [preview, setPreview] = useState<Preview | null>(null)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [result, setResult] = useState<BroadcastReceipt | null>(null)
  const active = useRef<AbortController | null>(null)
  const textInput = useRef<HTMLTextAreaElement>(null)
  const previewText = useRef<HTMLParagraphElement>(null)
  const titleId = useId()
  const descriptionId = useId()
  const messageId = useId()
  const message = draft.trim()

  useEffect(() => () => active.current?.abort(), [])
  useEffect(() => {
    if (preview) previewText.current?.focus()
  }, [preview])

  function ownsRequest() {
    const live = authSession.peek()
    return currentSessionEpoch() === epoch && canBroadcast(live)
      && live.accountId === session.accountId && live.workspaceId === session.workspaceId
  }

  async function act(intent: Intent) {
    if (active.current || result || !ownsRequest()) return
    const controller = new AbortController()
    active.current = controller
    setBusy(true)
    setError(null)
    const current = () => !controller.signal.aborted && ownsRequest()
    try {
      if (intent === 'preview') {
        if (!message || preview) return
        const response = await previewOperatorBroadcast(message, controller.signal)
        if (!response.ok) throw new Error('broadcast preview missing')
        const staged = response.value
        if (staged.preview.payload.message !== message) throw new Error('broadcast preview changed')
        if (current()) setPreview({ token: staged.confirm_token, message: staged.preview.payload.message })
      } else if (preview) {
        const receipt = await confirmOperatorBroadcast(preview.token, intent, controller.signal)
        if (!current()) return
        if (!receipt.ok || receipt.value.decision !== intent) throw new Error('broadcast confirmation missing')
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
          setResult({
            kind: 'recorded',
            text: response.status === 'deferred'
              ? '방송이 저장됐습니다. 멘션 전달은 대기 중입니다.'
              : '방송이 저장됐습니다. 수신 Keeper의 대화에서 확인할 수 있습니다.',
          })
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
      if (current()) setBusy(false)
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
    <button type="button" className="btn-ghost" onClick=${() => setOpen(true)}>Keeper 방송</button>
    ${open && html`
      <${DialogOverlay}
        labelledBy=${titleId}
        describedBy=${descriptionId}
        onClose=${close}
        initialFocusRef=${textInput}
        overlayClass="fixed inset-0 z-[var(--z-modal)] grid place-items-center bg-black/60 p-4"
        panelClass="max-h-[90vh] w-full max-w-lg overflow-auto rounded-[var(--r-2)] border border-[var(--color-border-default)] bg-[var(--color-bg-surface)] p-5 shadow-[var(--shadow-3)]"
      >
        <h2 id=${titleId}>Keeper 방송</h2>
        <p id=${descriptionId}>이 작업공간의 Keeper들에게 운영자 발신으로 보냅니다.</p>
        ${preview ? html`
          <p ref=${previewText} tabIndex=${-1} className="my-3 whitespace-pre-wrap break-words">${preview.message}</p>
        ` : html`
          <label className="mt-3 block" htmlFor=${messageId}>메시지</label>
          <textarea
            className="mt-1 w-full rounded-[var(--r-1)] border border-[var(--color-border-default)] bg-[var(--color-bg-surface)] px-3 py-2"
            id=${messageId}
            ref=${textInput}
            rows=${4}
            value=${draft}
            disabled=${busy}
            onInput=${(event: SyntheticEvent) => setDraft((event.currentTarget as HTMLTextAreaElement).value)}
          ></textarea>
        `}
        ${error && html`<p className="ap-error" role="alert">${error}</p>`}
        ${result && html`<p role=${result.kind === 'recorded' ? 'status' : 'alert'}>${result.text}</p>`}
        <div className="mt-4 flex justify-end gap-2" aria-busy=${busy}>
          <button type="button" className="btn-ghost" disabled=${busy} onClick=${close}>
            ${result ? '닫기' : '취소'}
          </button>
          ${!result && (preview
            ? html`<button type="button" className="btn-primary" disabled=${busy} onClick=${() => void act('confirm')}>방송 보내기</button>`
            : html`<button type="button" className="btn-primary" disabled=${busy || !message} onClick=${() => void act('preview')}>미리보기</button>`)}
        </div>
      <//>
    `}
  `
}
