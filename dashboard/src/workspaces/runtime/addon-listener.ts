/** Private inbox fields travel on the operator port, never in a Lane observation. */
import { isRecord } from '../../lib/type-guards'

export interface ListenerMessage {
  readonly message_id: string
  readonly kind: 'question' | 'opinion'
  readonly text: string
}

export interface ListenerReceipt extends ListenerMessage {
  readonly request_id: string
  readonly notification: 'pending' | 'sending' | 'retained' | 'manual' | 'unconfirmed'
  readonly state: 'pending' | 'answered' | 'queued' | 'spoken' | 'unconfirmed'
  readonly answer: string | null
}

export interface ListenerPage {
  readonly item: ListenerReceipt
  readonly older: string | null
  readonly newer: string | null
}

function valid(value: unknown): value is string {
  return typeof value === 'string' && value.trim().length > 0
}

export function listenerReceipt(raw: unknown, request: string): ListenerReceipt | null {
  if (!isRecord(raw) || raw.request_id !== request) return null
  const { message_id, kind, text, notification, state, answer, delivery } = raw
  if (!valid(message_id) || !valid(text) || (kind !== 'question' && kind !== 'opinion')) return null
  if (notification !== 'pending' && notification !== 'sending' && notification !== 'retained'
    && notification !== 'manual' && notification !== 'unconfirmed') return null
  if (state === 'pending') {
    if (answer !== null || delivery !== null) return null
  } else {
    if (state !== 'answered' && state !== 'queued' && state !== 'spoken' && state !== 'unconfirmed') return null
    if (!valid(answer) || delivery !== (state === 'answered' ? 'screen' : 'on_air')) return null
  }
  return { request_id: request, message_id, kind, text, notification, state, answer }
}

// null is an empty inbox. Missing or inconsistent mail does not invalidate playback.
export function listenerPage(raw: unknown, request: string | null): ListenerPage | null | undefined {
  if (!request || raw === null) return null
  if (!isRecord(raw)) return undefined
  const { older, newer } = raw
  const item = listenerReceipt(raw.item, request)
  if (!item || (older !== null && !valid(older)) || (newer !== null && !valid(newer))) return undefined
  return { item, older, newer }
}
