import { html } from '../../lib/html'
import { isImeComposing } from '../../lib/keyboard'
import { useEffect, useId, useMemo, useRef, useState, type KeyboardEvent as ReactKeyboardEvent, type SyntheticEvent } from 'react'
import {
  AttachmentComposer,
  readyAttachmentsOf,
  revokeComposerPreviews,
  type ComposerAttachmentItem,
} from '../../components/attachments/attachment-composer'
import { isEpochCurrent } from '../../core/auth'
import { subscribeObserverFrames, subscribeObserverReconnect } from '../../core/observer'
import { isUuid, randomUuid } from '../../lib/uuid'
import {
  DISCORD_REPLY_CONTENT_LIMIT,
  DISCORD_REPLY_FILE_LIMIT,
  discordMessageUrl,
  discordReplyBody,
  discordReplyBodyFields,
  discordVoiceSource,
  isDiscordReplySettled,
  repeatsAttachment,
  requestDiscordReply,
  type DiscordReplyAuthority,
  type DiscordReplyBody,
  type DiscordReplyReceipt,
  type DiscordReplyTarget,
} from './discord-reply'

type Scope = { readonly authority: DiscordReplyAuthority & { epoch: number }; readonly storageKey: string }
type Operation = { readonly id: string; readonly fingerprint: string | null }
type Attempt = Operation & { readonly body?: DiscordReplyBody; readonly receipt?: DiscordReplyReceipt }

// A text reply hashes its text, so an operation saved before files existed
// still matches. An attachment id names its bytes.
async function fingerprint(id: string, body: DiscordReplyBody): Promise<string | null> {
  const value = body.kind === 'text' ? [id, body.content] : [id, discordReplyBodyFields(body)]
  const digest = await globalThis.crypto?.subtle?.digest('SHA-256', new TextEncoder().encode(JSON.stringify(value)))
  return digest ? Array.from(new Uint8Array(digest), byte => byte.toString(16).padStart(2, '0')).join('') : null
}

function loadOperation(storageKey: string): Operation | null {
  try {
    const text = sessionStorage.getItem(storageKey)
    if (!text) return null
    const value: unknown = JSON.parse(text)
    if (!value || typeof value !== 'object' || !('id' in value) || !isUuid(value.id) || !('fingerprint' in value)) return null
    if (value.fingerprint !== null && (typeof value.fingerprint !== 'string' || !/^[0-9a-f]{64}$/.test(value.fingerprint))) return null
    return { id: value.id, fingerprint: value.fingerprint }
  } catch {
    return null
  }
}

function keepOperation(storageKey: string, operation: Operation | null): void {
  try {
    if (operation === null) sessionStorage.removeItem(storageKey)
    else sessionStorage.setItem(storageKey, JSON.stringify({ id: operation.id, fingerprint: operation.fingerprint }))
  } catch {
    // Private windows or storage policies can prevent reload recovery.
  }
}

function receiptLabel(receipt: DiscordReplyReceipt): string {
  if (receipt.state === 'sending') return 'Discord 전송 중…'
  if (receipt.state === 'delivered') return 'Discord 전송 완료'
  if (receipt.state === 'outcome_unknown') return 'Discord 전송 여부를 확인할 수 없습니다.'
  if (receipt.state === 'refused') {
    switch (receipt.reason) {
      case 'binding_changed': return '이 대화의 Keeper 바인딩이 바뀌어 전송하지 않았습니다.'
      case 'discord_unconfigured': return 'Discord 봇이 설정되지 않아 전송하지 않았습니다.'
      case 'local_request_refused': return 'MASC가 답장을 검증하지 못해 Discord로 보내지 않았습니다.'
      case 'discord_rejected': return 'Discord에서 답장을 거부했습니다.'
    }
  }
  return 'Discord 전송 상태를 확인할 수 없습니다.'
}

export function DiscordReplyPanel({ target, authority, originLabel, onClose }: {
  target: DiscordReplyTarget
  authority: Scope['authority']
  originLabel?: string
  onClose: () => void
}) {
  const scope = useMemo<Scope>(() => ({
    authority,
    storageKey: 'masc.discord-reply.' + JSON.stringify([
      authority.actor, authority.workspace.base_path, authority.workspace.masc_root,
      target.keeperName, target.chatId, target.origin.channelId, target.origin.messageId,
    ]),
  }), [authority, target.keeperName, target.chatId, target.origin.channelId, target.origin.messageId])
  const [attempt, setAttempt] = useState<Attempt | null>(() => loadOperation(scope.storageKey))
  const [draft, setDraft] = useState('')
  const [files, setFiles] = useState<readonly ComposerAttachmentItem[]>([])
  const [asVoice, setAsVoice] = useState(false)
  const filesRef = useRef(files)
  filesRef.current = files
  const [error, setError] = useState<string | null>(null)
  const [pending, setPending] = useState(false)
  const [notObserved, setNotObserved] = useState(false)
  const inputRef = useRef<HTMLTextAreaElement | null>(null)
  const activeRequest = useRef<AbortController | null>(null)
  // The operation the server's settle announcement is matched against. A send
  // sets it before its request goes out, so an announcement that arrives
  // before the answer to the send is not missed.
  const operationRef = useRef<string | null>(attempt?.id ?? null)
  // Each settle announcement for the operation, and each observer reconnect,
  // asks for one receipt read; `readSignals` is the last one answered.
  const [settleSignals, setSettleSignals] = useState(0)
  const readSignals = useRef(0)

  useEffect(() => () => {
    activeRequest.current?.abort()
    revokeComposerPreviews(filesRef.current)
  }, [])
  useEffect(() => {
    if (!attempt) inputRef.current?.focus()
  }, [attempt])

  async function run(currentScope: Scope, entry: Attempt, kind: 'send' | 'status', isFirstSend = false) {
    if (activeRequest.current || !isEpochCurrent(currentScope.authority.epoch)) return
    const controller = new AbortController()
    const current = () => !controller.signal.aborted && isEpochCurrent(currentScope.authority.epoch)
    activeRequest.current = controller
    setPending(true)
    setError(null)
    try {
      let admitted = entry
      if (kind === 'send') {
        if (entry.body === undefined) return
        const actualFingerprint = await fingerprint(entry.id, entry.body)
        if (!current()) return
        if (entry.fingerprint !== null && entry.fingerprint !== actualFingerprint) {
          setError('처음 입력한 답장과 내용이 다릅니다.')
          return
        }
        admitted = { ...entry, fingerprint: actualFingerprint }
        if (isFirstSend || entry.fingerprint === null) keepOperation(currentScope.storageKey, admitted)
        operationRef.current = admitted.id
        setAttempt(admitted)
        // An earlier "no record" answer says nothing about this send.
        setNotObserved(false)
      }
      const request = kind === 'send' && admitted.body !== undefined
        ? { kind: 'send' as const, body: admitted.body }
        : { kind: 'status' as const }
      const result = await requestDiscordReply(currentScope.authority.workspace, target, admitted.id, request, controller.signal)
      if (!current()) return
      if (result.ok) {
        setNotObserved(false)
        setAttempt({ ...admitted, receipt: result.value })
        if (result.value.state === 'delivered') {
          setDraft('')
          setAsVoice(false)
          revokeComposerPreviews(filesRef.current)
          setFiles([])
        }
        return
      }
      const { status, message } = result.error
      if (isFirstSend && status !== null && [400, 401, 403, 409, 413, 429].includes(status)) {
        keepOperation(currentScope.storageKey, null)
        setAttempt(null)
      }
      if (kind === 'status' && status === 404) {
        setNotObserved(true)
        setError('서버에서 이 작업의 전송 기록을 아직 찾지 못했습니다.')
      } else {
        setError(message)
      }
    } catch (cause) {
      if (current()) setError(cause instanceof Error ? cause.message : 'Discord 전송 결과를 확인할 수 없습니다.')
    } finally {
      if (activeRequest.current === controller) {
        activeRequest.current = null
        if (current()) setPending(false)
      }
    }
  }

  // The server announces when a reply's receipt settles. A reconnect may
  // have dropped that announcement, so it asks for a read as well.
  useEffect(() => {
    const signal = () => setSettleSignals(count => count + 1)
    const stopFrames = subscribeObserverFrames(frame => {
      const operationId = operationRef.current
      if (operationId !== null && isDiscordReplySettled(frame, target.keeperName, operationId)) signal()
    })
    const stopReconnect = subscribeObserverReconnect(signal)
    return () => {
      stopFrames()
      stopReconnect()
    }
  }, [target.keeperName])

  // A restored operation is read once. A receipt that still says sending is
  // read again only when the server says it settled or the stream reconnects.
  // A signal that came while nothing was sending is spent, not saved for the
  // next operation; one that came while a send was out is read after it.
  useEffect(() => {
    if (!attempt) {
      readSignals.current = settleSignals
      return
    }
    if (pending || error) return
    if (!attempt.receipt) {
      void run(scope, attempt, 'status')
      return
    }
    if (attempt.receipt.state !== 'sending') {
      readSignals.current = settleSignals
      return
    }
    if (readSignals.current === settleSignals) return
    readSignals.current = settleSignals
    void run(scope, attempt, 'status')
  }, [scope, attempt, pending, error, settleSignals])

  const newReply = () => {
    if (pending || activeRequest.current) return
    keepOperation(scope.storageKey, null)
    operationRef.current = null
    setAttempt(null)
    setNotObserved(false)
    setError(null)
  }
  const voiceErrId = useId()
  const tooLongErrId = useId()
  const errorId = useId()
  const resumeDraft = notObserved && attempt !== null && !attempt.receipt && attempt.body === undefined
  const receipt = attempt?.receipt
  const terminal = receipt?.state === 'delivered' || receipt?.state === 'refused'
  const tooLong = [...draft].length > DISCORD_REPLY_CONTENT_LIMIT
  const ready = readyAttachmentsOf(files)
  const voiceOffered = files.length === 1 && ready.length === 1 && discordVoiceSource(ready[0]?.mime_type ?? '')
  const voice = voiceOffered && asVoice
  const voiceConflict = voice && draft.trim() !== ''
  const describedBy = [
    voiceConflict ? voiceErrId : null,
    tooLong ? tooLongErrId : null,
    error ? errorId : null,
  ].filter((id): id is string => id !== null).join(' ') || undefined
  const invalid = voiceConflict || tooLong || Boolean(error)
  // A file still uploading or failed holds the reply back rather than leaving it out.
  const body = ready.length === files.length
    ? discordReplyBody(draft, ready.map(file => file.id), voice)
    : null
  const canSend = body !== null && !tooLong && !pending

  return html`
    <form className="kp-discord-reply" aria-label="Discord 답장"
      onSubmit=${(event: SyntheticEvent) => {
        event.preventDefault()
        if (!canSend || body === null) return
        if (resumeDraft && attempt) void run(scope, { ...attempt, body }, 'send')
        else if (!attempt) void run(scope, { id: randomUuid(), fingerprint: null, body }, 'send', true)
      }}>
      <div className="kp-msg-head">
        <div className="kp-pill-row">
          <a href=${discordMessageUrl(target.origin, target.origin.messageId)} target="_blank" rel="noopener noreferrer">Discord 원본</a>
          ${originLabel && html`<span className="kp-pill" data-tone="info">${originLabel}</span>`}
        </div>
        <button type="button" className="btn-ghost" onClick=${onClose}>닫기</button>
      </div>
      ${(attempt === null || resumeDraft) && html`
        <${AttachmentComposer} items=${files} onChange=${setFiles} maxItems=${DISCORD_REPLY_FILE_LIMIT}
          triggerLabel="파일 첨부" disabled=${pending} onError=${setError}>
          <textarea className="kp-textarea" aria-label="Discord 답장 내용" rows="3" ref=${inputRef}
            aria-invalid=${invalid ? 'true' : undefined}
            aria-describedby=${describedBy}
            value=${draft} onInput=${(event: SyntheticEvent) => setDraft((event.currentTarget as HTMLTextAreaElement).value)}
            onKeyDown=${(event: ReactKeyboardEvent<HTMLTextAreaElement>) => {
              if (isImeComposing(event) || event.repeat || !(event.metaKey || event.ctrlKey) || event.key !== 'Enter') return
              if (!canSend) return
              event.preventDefault()
              event.currentTarget.form?.requestSubmit()
            }} />
        <//>
        ${voiceOffered && html`
          <label><input type="checkbox" checked=${asVoice}
            onChange=${(event: SyntheticEvent) => setAsVoice((event.currentTarget as HTMLInputElement).checked)} />
            음성 메시지로 보내기</label>
        `}
        ${voiceConflict && html`<p id=${voiceErrId} role="alert">음성 메시지에는 글을 함께 보낼 수 없습니다.</p>`}
        ${repeatsAttachment(ready.map(file => file.id)) && html`<p role="alert">내용이 같은 파일이 두 번 들어 있습니다. 하나를 빼 주세요.</p>`}
        ${tooLong && html`<p id=${tooLongErrId} role="alert">Discord 답장은 2,000자까지 보낼 수 있습니다.</p>`}
        <button className="btn-primary" type="submit" disabled=${!canSend}>${resumeDraft ? '같은 작업으로 다시 보내기' : 'Discord로 보내기'}</button>
      `}
      ${attempt && html`
        <div role="status">${receipt ? receiptLabel(receipt) : pending ? 'Discord 전송 결과 확인 중…' : 'Discord 전송 결과를 확인할 수 없습니다.'}</div>
        ${receipt?.state === 'delivered' && html`
          <a href=${discordMessageUrl(target.origin, receipt.messageId)} target="_blank" rel="noopener noreferrer">전송한 메시지 열기</a>
        `}
        <div className="kp-pill-row">
          ${terminal && html`<button type="button" className="btn-ghost" disabled=${pending} onClick=${newReply}>새 답장</button>`}
          ${!terminal && html`<button type="button" className="btn-ghost" disabled=${pending}
            onClick=${() => { void run(scope, attempt, 'status') }}>결과 확인</button>`}
          ${!receipt && error && attempt.body !== undefined && html`
            <button type="button" className="btn-ghost" disabled=${pending}
              onClick=${() => { void run(scope, attempt, 'send') }}>같은 요청 다시 보내기</button>
          `}
          ${!receipt && notObserved && html`
            <button type="button" className="btn-ghost" disabled=${pending} onClick=${newReply}>버리고 새 답장</button>
          `}
        </div>
        ${!receipt && notObserved && html`
          <p>앞서 보낸 요청이 서버에 늦게 도착하면 답장이 두 번 올라갈 수 있습니다. Discord 원본을 확인한 뒤 버리세요.</p>
        `}
      `}
      ${error && html`<div id=${errorId} className="ap-error" role="alert">${error}</div>`}
    </form>
  `
}
