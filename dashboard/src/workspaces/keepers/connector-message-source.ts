import { useEffect, useId, useRef, useState } from 'react'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { apiGet } from '../../core/transport'
import { html } from '../../lib/html'
import { activityPath, decodeFullMessage, isTenantChannel, type Receipt } from './external-activity'
import './connector-message-source.css'

interface Props {
  readonly personal: boolean
  readonly receipt: Exclude<Receipt, { service: 'webhook' }>
}

type Read =
  | { kind: 'closed' | 'reading' | 'missing' | 'failed' }
  | { kind: 'loaded'; text: string }

export function readReceiptText(receipt: Props['receipt'], personal: boolean, signal: AbortSignal) {
  const query = new URLSearchParams({ message_for: receipt.id })
  return apiGet<string | null>(activityPath(personal) + '?' + query, {
    cache: 'no-store', signal, decode: value => decodeFullMessage(value, receipt),
  })
}

/** Expansion is a fresh read for this exact session, message and disclosure.
 * A replaced preview may reflect new masking or another conversation. */
export function MessageSource({ personal, receipt }: Props) {
  const m = receipt.message
  if (m?.status !== 'shown' || !m.truncated
    || !isTenantChannel(receipt.service)) return null
  const key = JSON.stringify([sessionEpoch.value, personal, receipt.id, receipt.ts, receipt.keeper,
    receipt.service, receipt.tenantId, receipt.label, receipt.kind, m.context?.kind, m.context?.id,
    m.writer, m.authorId, m.text])
  return html`<${SourcePanel} key=${key} personal=${personal} receipt=${receipt} />`
}

function SourcePanel({ personal, receipt }: Props) {
  const target = useId()
  const [read, setRead] = useState<Read>({ kind: 'closed' })
  const active = useRef<AbortController | null>(null)
  useEffect(() => () => active.current?.abort(), [])

  const close = () => {
    active.current?.abort()
    active.current = null
    setRead({ kind: 'closed' })
  }
  const load = async () => {
    active.current?.abort()
    const request = new AbortController()
    active.current = request
    const epoch = currentSessionEpoch()
    setRead({ kind: 'reading' })
    const result = await readReceiptText(receipt, personal, request.signal)
    if (request.signal.aborted || active.current !== request || !isEpochCurrent(epoch)) return
    active.current = null
    if (!result.ok) {
      const absent = result.error.kind === 'forbidden' || result.error.kind === 'not_found'
        || result.error.kind === 'unauthorized' || result.error.kind === 'validation'
      setRead({ kind: absent ? 'missing' : 'failed' })
    } else if (result.value === null) {
      setRead({ kind: 'missing' })
    } else {
      setRead({ kind: 'loaded', text: result.value })
    }
  }
  const opened = read.kind !== 'closed'
  return html`<div className="ct-original">
    <button type="button" aria-expanded=${opened} aria-controls=${target}
      onClick=${opened ? close : () => { void load() }}>
      ${opened ? '원문 접기' : '원문 전체 보기'}
    </button>
    <div id=${target} hidden=${!opened}>
      ${read.kind === 'reading' && html`<span role="status">원문을 읽는 중…</span>`}
      ${read.kind === 'missing' && html`<span role="status">이 기록의 원문을 볼 수 없습니다.</span>`}
      ${read.kind === 'failed' && html`
        <span role="status">원문을 불러오지 못했습니다.</span>
        <button type="button" onClick=${() => { void load() }}>다시 시도</button>`}
      ${read.kind === 'loaded' && html`<pre dir="auto">${read.text}</pre>`}
    </div>
  </div>`
}
