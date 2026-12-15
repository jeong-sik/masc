import { useCallback, useEffect, useMemo, useState } from 'react'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { currentSessionEpoch } from '../../core/auth'
import { apiGet } from '../../core/transport'
import { isSecretJsonValue } from '../../components/primitives/structured-payload'
import { isCloudEventProtocol } from '../runtime/webhook-protocols'
import { parseDisplayJson } from '../../lib/display-json'
import { isRecord } from '../../lib/type-guards'
import { sanitizeConnectorLabel } from './keepers-api'

export const providers = {
  slack: 'Slack', discord: 'Discord', telegram: 'Telegram', imessage: 'iMessage', webhook: 'Webhook',
} as const

export const providerAliases = {
  slack: '슬랙', discord: '디스코드', telegram: '텔레그램', imessage: '아이메시지', webhook: '웹훅',
} satisfies Record<keyof typeof providers, string>

export const receiptStatus = {
  received: '수신됨', rejected: '거부됨', confirmed: '전송 확인', not_sent: '발신 안 됨', unconfirmed: '전송 미확인',
} as const
export const receiptActions = {
  message: '메시지 수신', ambient: '채널 관찰', reply: '답장', post: '메시지 발신',
  webhook_in: '수신', webhook_rejected: '수신 거부', webhook_out: '발신',
} as const

export type Channel = Exclude<keyof typeof providers, 'webhook'>
export const channels = (Object.keys(providers) as (keyof typeof providers)[])
  .filter((id): id is Channel => id !== 'webhook')

export function isChannel(id: string): id is Channel {
  return channels.some(channel => channel === id)
}

// Only these receipt sources record a workspace or server at delivery.
export function isTenantChannel(service: unknown) {
  return service === 'slack' || service === 'discord'
}

type Inbound = { readonly kind: 'message' | 'ambient' | 'webhook_in'; readonly state: 'received' }
type Outbound = { readonly kind: 'post' | 'reply' | 'webhook_out'; readonly state: 'confirmed' | 'not_sent' | 'unconfirmed' }

export const ACTIVITY_DETAIL_LABELS = {
  signature_invalid: '서명 불일치',
  missing_credential: '키 미설정',
  payload_invalid: '페이로드 오류',
  delivery_conflict: '중복 ID 충돌',
  dns_failed: 'DNS/주소 차단',
  connect_failed: '연결 실패',
  timeout: '시간 초과',
  http_error: 'HTTP 오류',
  authority_changed: '권한 변경',
  transport_unavailable: '전송 불가',
} as const

export type ActivityDetailCode = keyof typeof ACTIVITY_DETAIL_LABELS

interface Common {
  readonly id: string
  readonly ts: number
  readonly label: string | null
}

export type Receipt = Common & (
  | { readonly service: 'webhook'; readonly installation: string; readonly keeper: string | null
      readonly http: number | null; readonly receiptId: string | null; readonly detail: ActivityDetailCode | null }
    & (
      | (Inbound & { kind: 'webhook_in'; readonly delivery?: WebhookDelivery })
      | { readonly kind: 'webhook_rejected'; readonly state: 'rejected'; readonly http: number }
      | (Outbound & { kind: 'webhook_out' })
    )
  | { readonly service: Channel; readonly keeper: string; readonly http: null; readonly tenantId: string | null }
    & ((Inbound & { kind: 'message' | 'ambient' }) | (Outbound & { kind: 'post' | 'reply' }))
)

export interface WebhookDelivery {
  readonly count: number
  readonly firstAt: number
  readonly lastAt: number
  readonly cloudEvent?: {
    readonly mode: 'structured' | 'binary'
    readonly source: string | null
    readonly sourceKey: string
    readonly type: string | null
    readonly occurredAt: number | null
  }
}

export interface WebhookReceiptEvidence {
  readonly delivery?: WebhookDelivery
  readonly attempts?: readonly { readonly number: number; readonly at: number }[]
  readonly eventId: string
  readonly deliveryId: string
  readonly protocol: string
  readonly runId: string
  readonly installationId: string
  readonly bindingId: string
  readonly outputId: string
  readonly bodySha256: string
  readonly payload: unknown
}

function invalid(): never { throw new Error('수발신 기록의 형식을 확인할 수 없습니다.') }

export function isActivityId(value: unknown): value is string {
  return typeof value === 'string' && /^[0-9a-f]{64}$/.test(value)
}

function id(value: unknown): string {
  return isActivityId(value) ? value : invalid()
}

function label(value: unknown): string | null {
  if (typeof value !== 'string') return invalid()
  return sanitizeConnectorLabel(value)
}

function decodeDetail(value: unknown): ActivityDetailCode | null {
  if (value === undefined || value === null) return null
  if (typeof value === 'string' && Object.prototype.hasOwnProperty.call(ACTIVITY_DETAIL_LABELS, value)) {
    return value as ActivityDetailCode
  }
  return invalid()
}

function decodeReceiptId(value: unknown): string | null {
  if (value === undefined || value === null) return null
  if (typeof value === 'string' && /^webhook:[0-9a-f]{64}$/.test(value)) return value
  return invalid()
}

const ACTIVITY_PAGE_SIZE = 100

function seconds(value: unknown): number {
  if (typeof value !== 'number' || !Number.isFinite(new Date(value * 1000).getTime())) return invalid()
  return value
}

function eventLabel(value: unknown) {
  if (value === null) return null
  const displayed = label(value)
  return displayed && displayed === value && !isSecretJsonValue(displayed) ? displayed : null
}

function decodeDelivery(raw: unknown): WebhookDelivery {
  if (!isRecord(raw) || typeof raw.count !== 'number' || !Number.isSafeInteger(raw.count) || raw.count < 1) return invalid()
  const delivery = { count: raw.count, firstAt: seconds(raw.first_at), lastAt: seconds(raw.last_at) }
  if (delivery.count === 1 && delivery.firstAt !== delivery.lastAt) return invalid()
  const event = raw.cloud_event
  if (event === undefined) return delivery
  if (!isRecord(event) || (event.mode !== 'binary' && event.mode !== 'structured')) return invalid()
  return { ...delivery, cloudEvent: {
    mode: event.mode, source: eventLabel(event.source), sourceKey: id(event.source_key), type: eventLabel(event.type),
    occurredAt: event.occurred_at === null ? null : seconds(event.occurred_at),
  } }
}

function decodeHistory(raw: Record<string, unknown>, protocol: string) {
  if (raw.delivery === undefined && raw.attempts === undefined) return {}
  const delivery = decodeDelivery(raw.delivery)
  if (!!delivery.cloudEvent !== isCloudEventProtocol(protocol)
    || (protocol === 'cloudevents_hmac_v1' && delivery.cloudEvent?.mode !== 'structured')) return invalid()
  if (!Array.isArray(raw.attempts) || raw.attempts.length !== Math.min(delivery.count, ACTIVITY_PAGE_SIZE)) return invalid()
  const attempts = raw.attempts.map((item, index) => {
    const number = delivery.count - index
    if (!isRecord(item) || item.number !== number) return invalid()
    const at = seconds(item.at)
    if ((index === 0 && at !== delivery.lastAt) || (number === 1 && at !== delivery.firstAt)) return invalid()
    return { number, at }
  })
  return { delivery, attempts }
}

function decodeReceipt(value: unknown): Receipt {
  if (!isRecord(value)) return invalid()
  const { ts, service, kind, keeper, state, installation, http_status: http } = value
  if (typeof ts !== 'number' || seconds(ts) <= 0) return invalid()
  if (value.delivery !== undefined && (service !== 'webhook' || kind !== 'webhook_in')) return invalid()
  if (keeper !== null && (typeof keeper !== 'string' || !keeper.trim())) return invalid()
  const base = { id: id(value.id), ts, label: value.label === null ? null : label(value.label) }
  if (value.tenant_id != null && !isTenantChannel(service)) return invalid()
  // Do not merge a malformed identifier into another workspace by stripping
  // characters from it. A missing displayable id still leaves a valid receipt.
  const observed = value.tenant_id == null ? null : label(value.tenant_id)
  const tenantId = observed === value.tenant_id ? observed : null
  if (service === 'webhook') {
    if (!base.label) return invalid()
    const receiptId = decodeReceiptId(value.receipt_id)
    const detail = decodeDetail(value.detail)
    const port = { ...base, service, keeper, installation: label(installation) ?? invalid(), detail } as const
    if (kind === 'webhook_in' && state === 'received' && http === null) {
      if (value.delivery === undefined) return { ...port, kind, state, http, receiptId }
      const delivery = decodeDelivery(value.delivery)
      if (!receiptId || delivery.firstAt !== ts) return invalid()
      return { ...port, kind, state, http, receiptId, delivery }
    }
    if (receiptId !== null) return invalid()
    if (kind === 'webhook_rejected' && state === 'rejected') {
      if (typeof http !== 'number' || !Number.isInteger(http) || http < 400 || http > 599) return invalid()
      return { ...port, kind, state, http, receiptId: null }
    }
    if (kind !== 'webhook_out') return invalid()
    if (http !== null && (typeof http !== 'number' || !Number.isInteger(http) || http < 100 || http > 599)) return invalid()
    const ok = http !== null && http >= 200 && http < 300
    if ((state === 'confirmed' && ok) || (state === 'unconfirmed' && !ok) || (state === 'not_sent' && http === null)) {
      return { ...port, kind, state, http, receiptId: null }
    }
    return invalid()
  }
  if (service !== 'slack' && service !== 'discord' && service !== 'telegram' && service !== 'imessage') return invalid()
  if (keeper === null || installation !== null || http !== null) return invalid()
  if ((kind === 'message' || kind === 'ambient') && state === 'received') return { ...base, keeper, service, kind, state, http, tenantId }
  if ((kind === 'post' || kind === 'reply') && (state === 'confirmed' || state === 'not_sent' || state === 'unconfirmed')) {
    return { ...base, keeper, service, kind, state, http, tenantId }
  }
  return invalid()
}

export function decodeWebhookReceiptEvidence(raw: unknown): WebhookReceiptEvidence {
  if (!isRecord(raw) || !('payload' in raw)) throw new Error('수신 영수증 형식을 확인할 수 없습니다.')
  const str = (key: string) => {
    const v = raw[key]
    if (typeof v !== 'string') throw new Error(`수신 영수증 ${key} 형식이 올바르지 않습니다.`)
    return v
  }
  const protocol = str('protocol')
  return {
    ...decodeHistory(raw, protocol),
    eventId: str('event_id'),
    deliveryId: str('delivery_id'),
    protocol,
    runId: str('run_id'),
    installationId: str('installation_id'),
    bindingId: str('binding_id'),
    outputId: str('output_id'),
    bodySha256: str('body_sha256'),
    payload: raw.payload,
  }
}

export async function fetchWebhookReceipt(
  receiptId: string,
  signal?: AbortSignal,
): Promise<WebhookReceiptEvidence | null> {
  const path = `/api/v1/lane-webhook-receipts/${encodeURIComponent(receiptId)}`
  const result = await apiGet(path, {
    signal,
    timeoutMs: DEFAULT_GET_TIMEOUT_MS,
    bodyFormat: 'text',
    decode: raw => typeof raw === 'string' ? decodeWebhookReceiptEvidence(parseDisplayJson(raw)) : invalid(),
  })
  if (!result.ok) {
    if (result.error.kind === 'aborted' || result.error.kind === 'epoch_stale') return null
    throw new Error(result.error.message || '수신 영수증을 불러오지 못했습니다.')
  }
  if (result.value.eventId !== receiptId) throw new Error('요청한 수신 기록과 응답이 일치하지 않습니다.')
  return result.value
}

interface Page {
  readonly entries: readonly Receipt[]
  readonly next: string | null
}

function decodePage(raw: unknown, schema: string): Page {
  if (!isRecord(raw) || raw.schema !== schema || !Array.isArray(raw.entries)
    || raw.entries.length > ACTIVITY_PAGE_SIZE) return invalid()
  const entries = raw.entries.map(decodeReceipt)
  const next = raw.next === null ? null : id(raw.next)
  if (next !== null && next !== entries.at(-1)?.id) return invalid()
  if (new Set(entries.map(row => row.id)).size !== entries.length
    || entries.some((row, i) => i > 0 && row.ts > entries[i - 1]!.ts)) return invalid()
  return { entries, next }
}

export function decodeActivity(raw: unknown): Page {
  return decodePage(raw, 'masc.external_activity.v1')
}

export function decodeLatest(raw: unknown): readonly Receipt[] {
  const { entries, next } = decodePage(raw, 'masc.external_activity.latest.v1')
  const outcomes = entries.map(row => [row.service, row.kind, row.state].join(':'))
  if (next !== null || new Set(outcomes).size !== outcomes.length) return invalid()
  return entries
}

export function activityPath(personal: boolean): string {
  return personal ? '/api/v1/external-activity/mine' : '/api/v1/external-activity'
}

export type WebhookVisibility = 'all' | 'problems' | 'hidden'

interface Request {
  readonly before: string | null
}
interface History extends Page {
  readonly source: string
  readonly wireSource: string | null
  readonly pending: Request | null
  readonly failed: Request | null
}

type ReceiptSource = WebhookVisibility | { readonly fromId: string }

function firstPage(source: string): History {
  return { source, wireSource: null, entries: [], next: null, pending: { before: null }, failed: null }
}

// The display decoder can trim a label or omit an unsafe tenant. Retain
// only one exact wire comparison key in the reader, never in a route or
// rendered receipt. The same Webhook port can cross authorized Keepers.
function wireSource(value: unknown): string {
  if (!isRecord(value)) return invalid()
  return JSON.stringify([value.service, value.installation, value.label,
    value.service === 'webhook' ? null : value.keeper, value.tenant_id ?? null])
}

function precedes(newer: Receipt, older: Receipt) {
  return newer.ts > older.ts || (newer.ts === older.ts && newer.id > older.id)
}

function decodeLinkedPage(raw: unknown) {
  const page = decodeActivity(raw)
  if (!isRecord(raw) || !Array.isArray(raw.entries)) return invalid()
  const key = raw.entries.length ? wireSource(raw.entries[0]) : null
  if (raw.entries.some(entry => wireSource(entry) !== key)
    || page.entries.some((entry, i, rows) => i > 0 && !precedes(rows[i - 1]!, entry))) return invalid()
  return { ...page, wireSource: key }
}

function restart(source: string): History {
  return { ...firstPage(source), pending: null, failed: { before: null } }
}

function withCursor(path: string, before?: string | null) {
  return before ? path + (path.includes('?') ? '&' : '?') + new URLSearchParams({ before }) : path
}

// The first request identifies the cursor chain. A null view retires the
// additional channel read as soon as the filter or main page changes.
export function useExternalActivity(view: ReceiptSource | null = 'all', personal = false, start?: Receipt) {
  const fromId = typeof view === 'string' ? null : view?.fromId ?? null
  const channelsOnly = view === 'hidden'
  const query = new URLSearchParams()
  if (fromId !== null) query.set('from_id', fromId)
  else if (typeof view === 'string' && view !== 'all') query.set('webhooks', view)
  const base = activityPath(personal) + (query.size ? '?' + query.toString() : '')
  const source = view === null ? '' : withCursor(base, start?.id)
  const [history, setHistory] = useState<History>(() => firstPage(source))
  if (history.source !== source) setHistory(firstPage(source))
  const pending = source ? history.pending : null
  useEffect(() => {
    if (!pending) return
    const controller = new AbortController()
    const epoch = currentSessionEpoch()
    const current = () => !controller.signal.aborted && currentSessionEpoch() === epoch
    const path = withCursor(base, pending.before ?? start?.id)
    const failed = (discard = false) => {
      if (!current()) return
      setHistory(old => {
        if (old.pending !== pending) return old
        return discard ? restart(source)
          : { ...old, pending: null, failed: pending }
      })
    }
    const decode = (raw: unknown) => {
      if (fromId !== null) return decodeLinkedPage(raw)
      const page = decodeActivity(raw)
      if (channelsOnly && page.entries.some(row => row.service === 'webhook')) return invalid()
      return { ...page, wireSource: null }
    }
    void apiGet(path, { signal: controller.signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS, decode })
      .then(result => {
        if (!current()) return
        if (!result.ok) {
          const { status, kind } = result.error
          return failed(fromId !== null
            && (kind === 'decode' || status === 400 || status === 401 || status === 403 || status === 404))
        }
        setHistory(old => {
          if (old.pending !== pending) return old
          const page = result.value
          if (pending.before === null) {
            const first = page.entries[0]
            if (fromId !== null && first?.id !== fromId) return restart(source)
            if (start && first && (start.id === first.id || !precedes(start, first))) return restart(source)
            return { source, ...page, pending: null, failed: null }
          }
          if (fromId !== null && page.entries.length && page.wireSource !== old.wireSource) return restart(source)
          const seen = new Set(old.entries.map(e => e.id))
          const last = old.entries.at(-1)
          const first = page.entries[0]
          if ((fromId !== null || channelsOnly) && first && (!last || !precedes(last, first))) return restart(source)
          if (!last || page.entries.some(entry => entry.ts > last.ts || seen.has(entry.id))) {
            return { ...old, pending: null, failed: pending }
          }
          return { ...old, entries: [...old.entries, ...page.entries], next: page.next, pending: null, failed: null }
        })
      }, () => failed())
    return () => controller.abort()
  }, [pending, source, base, start, fromId, channelsOnly])

  const refresh = useCallback(() => setHistory(firstPage(source)), [source])
  const requestMore = useCallback(() => setHistory(old => {
    if (old.pending || (!old.failed && !old.next)) return old
    return { ...old, pending: old.failed ?? { before: old.next }, failed: null }
  }), [])
  const { entries, next, failed } = history
  return { entries, next, pending, failed, requestMore, refresh }
}

// Webhooks can fill an entire page. Once the reader
// selects a messenger, continue from the last loaded chat (or the newest
// chat if none was visible). Keep the mixed page and its cursor for reset.
export function useTimelineActivity(visibility: WebhookVisibility, personal: boolean, messagesOnly: boolean) {
  const mixed = useExternalActivity(visibility, personal)
  const extend = messagesOnly && visibility !== 'hidden' && !!mixed.next && !mixed.failed && !mixed.pending
    && mixed.entries.some(row => row.service === 'webhook')
  const lastChat = useMemo(() => extend ? mixed.entries.filter(row => isChannel(row.service)).at(-1) : undefined,
    [extend, mixed.entries])
  const older = useExternalActivity(extend ? 'hidden' : null, personal, lastChat)
  const entries = useMemo(() => extend ? [...mixed.entries, ...older.entries] : mixed.entries,
    [extend, mixed.entries, older.entries])
  return extend ? { ...older, entries, refresh: mixed.refresh } : mixed
}
