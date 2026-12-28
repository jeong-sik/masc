import { useId, useLayoutEffect, useRef, useState, type ChangeEvent, type KeyboardEvent } from 'react'
import { VoiceInput } from '../../components/common/voice-input'
import { html } from '../../lib/html'
import { isImeComposing } from '../../lib/keyboard'
import { randomUuid } from '../../lib/uuid'
import type { ListenerMessage, ListenerPage, ListenerReceipt } from './addon-listener'
import type { MediaSession } from './addon-media'

interface Props {
  readonly request: string
  readonly session: MediaSession
  readonly current: () => boolean
  readonly refresh: () => void
  readonly refreshIfPassive: () => void
  readonly page: ListenerPage | null | undefined
  readonly live: boolean
  readonly disabled: boolean
}

// The Add-on reserves part of the private message frame for its envelope.
const messageBytes = 1500

function status(item: ListenerReceipt): string {
  switch (item.state) {
    case 'answered': return '화면 답변'
    case 'queued': return '답변이 곡 뒤 낭독을 기다립니다.'
    case 'spoken': return '방송에서 답변을 읽었습니다.'
    case 'unconfirmed': return '답변이 방송에서 재생됐는지 확인할 수 없습니다.'
    case 'pending':
      switch (item.notification) {
        case 'manual': return '저장됨 · DJ에게 받은함 확인을 요청해 주세요.'
        case 'pending':
        case 'sending': return '저장됨 · DJ 알림 전송 중'
        case 'retained': return 'DJ 알림 접수 · 답변 대기'
        case 'unconfirmed': return '저장됨 · DJ 알림 접수를 확인하지 못했습니다.'
      }
  }
}

/** Keyed by the parent episode. History never changes the live transport target. */
export function AddonMediaFeedback({ request, session, current, refresh, refreshIfPassive, page, live, disabled }: Props) {
  const label = useId()
  const [kind, setKind] = useState<ListenerMessage['kind']>('question')
  const [draft, setDraft] = useState('')
  const [recording, setRecording] = useState(false)
  const [sending, setSending] = useState(false)
  const [issue, setIssue] = useState<string | null>(null)
  const [sent, setSent] = useState<ListenerReceipt | null>(null)
  const [history, setHistory] = useState<ListenerPage | null>(null)
  const [navigating, setNavigating] = useState(false)
  const [historyError, setHistoryError] = useState(false)
  const inFlight = useRef(false)
  const attempt = useRef<ListenerMessage | null>(null)
  const text = draft.trim()
  const size = new TextEncoder().encode(text).length
  const unavailable = disabled || page === undefined
  const canSend = live && !unavailable && !sending && !recording
    && size > 0 && size <= messageBytes && !text.includes('\0')

  // An acknowledgement can be a retry of an older letter. Only the worker
  // knows the inbox order. Never manufacture page links from the last draft.
  const selected = history && page?.item.message_id !== history.item.message_id ? history : page
  useLayoutEffect(() => {
    if (sending) return
    for (const item of [page?.item, history?.item]) {
      if (!item) continue
      if (item.message_id === sent?.message_id) setSent(null)
      const pending = attempt.current
      if (!pending || pending.message_id !== item.message_id
        || pending.kind !== item.kind || pending.text !== item.text) continue
      attempt.current = null
      setIssue(null)
      if (kind === item.kind && text === item.text) setDraft('')
    }
  }, [page, history, sending, sent, text, kind])
  const navigate = async (id: string | null) => {
    if (!current() || unavailable || navigating || sending) return
    setHistoryError(false)
    if (!id || id === page?.item.message_id) {
      setHistory(null)
      if (!id || history?.item.message_id === id) refresh()
      return
    }
    setNavigating(true)
    try {
      const older = await session.history(request, id)
      if (current()) setHistory(older)
    } catch {
      if (current()) setHistoryError(true)
    } finally {
      if (current()) setNavigating(false)
    }
  }

  const submit = async () => {
    if (!current() || !canSend || inFlight.current || navigating) return
    const last = attempt.current
    const message = last && last.kind === kind && last.text === text
      ? last : { message_id: randomUuid(), kind, text }
    attempt.current = message
    inFlight.current = true
    setSending(true)
    setIssue(null)
    try {
      const receipt = await session.submit(request, message)
      if (!current()) return
      attempt.current = null
      setSent(receipt)
      setHistory(null)
      setHistoryError(false)
      setDraft('')
      refreshIfPassive()
    } catch {
      if (current()) setIssue('접수를 확인하지 못했습니다. 같은 내용으로 다시 보내면 기존 접수를 확인합니다.')
    } finally {
      if (current()) {
        inFlight.current = false
        setSending(false)
      }
    }
  }
  if (!live && !sent && !selected && !draft && page !== undefined) return null
  return html`
    <section className="addon-feedback" aria-labelledby=${label}>
      <div className="addon-playbar-row">
        <strong id=${label}>청취자 사연</strong>
        ${page === undefined && html`<span role="alert">사연을 읽지 못했습니다. 새로고침해 주세요.</span>`}
      </div>
      ${sent && html`
        <div className="addon-mail">
          <div className="addon-playbar-row">
            <strong>보낸 사연</strong>
            <span role="status">${status(sent)}</span>
            <button type="button" className="btn-ghost" disabled=${unavailable || sending || navigating}
              onClick=${() => void navigate(sent.message_id)}>사연 확인</button>
          </div>
          <p>${sent.text}</p>
          ${sent.answer && html`<p className="addon-answer"><strong>DJ</strong> ${sent.answer}</p>`}
        </div>
      `}
      ${selected && html`
        <div className="addon-mail">
          <div className="addon-playbar-row">
            <strong>${selected.item.kind === 'question' ? '질문' : '의견'}</strong>
            <span role="status">${status(selected.item)}</span>
          </div>
          <p>${selected.item.text}</p>
          ${selected.item.answer && html`<p className="addon-answer"><strong>DJ</strong> ${selected.item.answer}</p>`}
          ${(selected.older || selected.newer || history) && html`
            <div className="addon-playbar-row">
              <button type="button" className="btn-ghost" disabled=${unavailable || sending || navigating || !selected.older}
                onClick=${() => void navigate(selected.older)}>이전 사연</button>
              <button type="button" className="btn-ghost" disabled=${unavailable || sending || navigating || !selected.newer}
                onClick=${() => void navigate(selected.newer)}>다음 사연</button>
              ${history && html`
                <button type="button" className="btn-ghost" disabled=${unavailable || sending || navigating}
                  onClick=${() => void navigate(history.item.message_id)}>답변 확인</button>
                <button type="button" className="btn-ghost" disabled=${unavailable || sending || navigating}
                  onClick=${() => void navigate(null)}>최근 사연</button>
              `}
            </div>
          `}
        </div>
      `}
      ${historyError && html`<p role="alert">선택한 사연을 읽지 못했습니다.</p>`}
      ${(live || draft) && html`
        <div className="addon-playbar-row" role="group" aria-label="사연 종류">
          ${(['question', 'opinion'] as const).map(value => html`
            <button type="button" key=${value} disabled=${!live || sending}
              className=${value === kind ? 'btn-primary' : 'btn-ghost'} aria-pressed=${value === kind}
              onClick=${() => setKind(value)}>${value === 'question' ? '질문' : '의견'}</button>
          `)}
          <span className="addon-size" role=${size > messageBytes ? 'alert' : undefined}>${size} / ${messageBytes} B</span>
        </div>
        <textarea rows="2" aria-label="DJ에게 보낼 사연" value=${draft} readOnly=${!live || sending}
          placeholder=${kind === 'question' ? 'DJ에게 질문을 남겨 보세요.' : '오늘 방송은 어떠셨습니까?'}
          onChange=${(event: ChangeEvent<HTMLTextAreaElement>) => setDraft(event.currentTarget.value)}
          onKeyDown=${(event: KeyboardEvent<HTMLTextAreaElement>) => {
            if (!isImeComposing(event) && !event.repeat && (event.metaKey || event.ctrlKey) && event.key === 'Enter' && canSend && !navigating) {
              event.preventDefault()
              void submit()
            }
          }} />
        ${live && html`
          <div className="addon-playbar-row">
            ${!sending && html`<${VoiceInput} signal=${session.signal} onActiveChange=${setRecording}
              onTranscript=${(value: string) => setDraft(previous => previous ? previous + ' ' + value : value)} />`}
            <button type="button" className="btn-primary addon-send" disabled=${!canSend || navigating}
              onClick=${() => void submit()}>${sending ? '접수 중…' : kind === 'question' ? '질문 보내기' : '의견 보내기'}</button>
          </div>
          <p>녹음은 글로 변환됩니다. 확인 후 보내면 DJ가 화면이나 방송에서 답할 수 있습니다.</p>
        `}
      `}
      ${issue && html`<p role="alert">${issue}</p>`}
    </section>
  `
}
