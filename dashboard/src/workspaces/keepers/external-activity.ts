import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { apiGet } from '../../core/transport'
import { isSecretJsonValue } from '../../components/primitives/structured-payload'
import { isCloudEventProtocol } from '../runtime/webhook-protocols'
import { parseDisplayJson } from '../../lib/display-json'
import { isRecord } from '../../lib/type-guards'
import { decodeReceiptDocument, receiptLines, type ReceiptDocument } from './connector-message-data'
import { decodeUploads, type UploadReport, type DeliveryState } from './connector-upload-report'
import { slackText } from './connector-slack-text'
import { sanitizeConnectorLabel, sanitizeConnectorText } from './connector-safe-text'

export const providers = {
  slack: 'Slack', discord: 'Discord', telegram: 'Telegram', imessage: 'iMessage', webhook: 'Webhook',
} as const

export const providerAliases = {
  slack: '슬랙', discord: '디스코드', telegram: '텔레그램', imessage: '아이메시지', webhook: '웹훅',
} satisfies Record<keyof typeof providers, string>

export const receiptStatus = {
  received: '수신됨', rejected: '거절됨', confirmed: '전송 확인', not_sent: '발신 안 됨', unconfirmed: '전송 미확인',
} as const
export const receiptActions = {
  message: '메시지 수신', ambient: '채널 관찰', reply: '답장', post: '메시지 발신',
  webhook_in: '수신', webhook_rejected: '수신 거절', webhook_out: '발신',
} as const

/** What came of a receipt, before the evidence about its files. */
export const stateOutcome = {
  received: 'succeeded', rejected: 'failed', confirmed: 'succeeded', not_sent: 'failed', unconfirmed: 'unsettled',
} as const satisfies Record<keyof typeof receiptStatus, string>

export const receiptFlow = (state: keyof typeof receiptStatus) => state === 'received' || state === 'rejected' ? 'in' : 'out'

export type Channel = Exclude<keyof typeof providers, 'webhook'>
export const channels = (Object.keys(providers) as (keyof typeof providers)[])
  .filter((id): id is Channel => id !== 'webhook')

export function isChannel(id: unknown): id is Channel {
  return channels.some(channel => channel === id)
}

// Only these receipt sources record a workspace or server at delivery.
export function isTenantChannel(service: unknown) {
  return service === 'slack' || service === 'discord'
}

/** The status a row shows. A kept arrival was received, and its connection's
 * condition did not hold, so no cable rang. */
export function receiptLabel(receipt: Receipt): string {
  if (receipt.kind === 'message' && receipt.reservedBotTs) return '추가 봇 요청 생략'
  return receipt.kind === 'webhook_in' && receipt.kept ? '넘기지 않음' : receiptStatus[receipt.state]
}

type Inbound = { readonly kind: 'message' | 'ambient' | 'webhook_in'; readonly state: 'received' }
type Outbound = { readonly kind: 'post' | 'reply' | 'webhook_out'; readonly state: DeliveryState }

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

/** One file a post sent: its name, media type and size, never its bytes. */
export interface ChatFile {
  readonly name: string | null
  readonly mediaType: string | null
  readonly bytes: number | null
}

/** Who wrote a shown message: the sender an inbound row names, the Keeper, or
 * an operator who replied from the Dashboard on the Keeper's account. */
export type ChatWriter = 'sender' | 'keeper' | 'operator'

/** Who said what, read from the Keeper's own record with the page. `missing`:
 * the record no longer holds it. `withheld`: the record names another place.
 * `files` is present only where the record lists what was sent. */
export type ChatMessage =
  | ReceiptDocument & { readonly status: 'shown'; readonly author: string | null; readonly authorId: string | null
      readonly text: string; readonly truncated: boolean; readonly writer: ChatWriter
      /** Only a Slack app mention that reserved the thread. Empty means that
       *  this page contains no linked answer, not that a send failed. */
      readonly botThreadReplies?: readonly DeliveryState[]
      readonly files?: readonly ChatFile[] }
  | { readonly status: 'missing' | 'withheld' }

interface Common {
  readonly id: string
  readonly ts: number
  readonly label: string | null
}

type UploadEvidence =
  | { readonly uploads?: UploadReport; readonly uploadsUnreadable?: never }
  | { readonly uploads?: never; readonly uploadsUnreadable: true }

export type Receipt = Common & (
  | { readonly service: 'webhook'; readonly installation: string; readonly keeper: string | null
      readonly http: number | null; readonly receiptId: string | null; readonly detail: ActivityDetailCode | null }
    & (
      | (Inbound & { kind: 'webhook_in'; readonly delivery?: WebhookDelivery; readonly kept?: true })
      | { readonly kind: 'webhook_rejected'; readonly state: 'rejected'; readonly http: number }
      | (Outbound & { kind: 'webhook_out' })
    )
  | { readonly service: Channel; readonly keeper: string; readonly http: null; readonly tenantId: string | null
      readonly message?: ChatMessage }
    & ((Inbound & { kind: 'message' | 'ambient'; readonly reservedBotTs?: string })
      | (Outbound & { kind: 'post' | 'reply' } & UploadEvidence))
)

// A confirmed answer can have an unconfirmed or missing file. Keep the
// provider's message verdict intact while projecting all delivery evidence
// into the same status for Settings, timeline filters and folded threads.
export function receiptDelivery(receipt: Receipt) {
  const evidence = receipt.kind === 'reply' || receipt.kind === 'post' ? receipt : undefined
  const uploads = evidence?.uploads
  const unreadable = evidence?.uploadsUnreadable === true
  const uncertain = (uploads?.counts.unconfirmed ?? 0) > 0
  const missing = (uploads?.counts.not_sent ?? 0) > 0
  const hasFileIssues = unreadable || uncertain || missing
  const own = stateOutcome[receipt.state]
  const outcome = own === 'unsettled' || uncertain || (unreadable && own === 'succeeded') ? 'unsettled'
    : own === 'failed' || missing ? 'failed' : 'succeeded'
  const status = hasFileIssues && receipt.state === 'confirmed'
    ? receipt.kind === 'post' ? '본문 확인' : '답변 확인'
    : receiptLabel(receipt)
  const headline = unreadable ? status + ' · 첨부 기록을 읽지 못했습니다'
    : hasFileIssues ? status + ' · 첨부 ' + [uncertain && '미확인', missing && '누락'].filter(Boolean).join('·')
    : status
  return { uploads, hasFileIssues, outcome, headline } as const
}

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
  /** The event a github_v1 sender named in X-GitHub-Event. null: named, but
   * not a label the list may show. */
  readonly githubEvent?: string | null
}

/** What named the arrival: the sender's delivery ID, or the name that the
 * connection's `event_key` made; nothing; or the Dashboard's test signal, which
 * has none. */
export type WebhookReceiptSource =
  | { readonly kind: 'sender'; readonly deliveryId: string }
  | { readonly kind: 'unnamed' }
  | { readonly kind: 'test_signal' }

export interface WebhookReceiptEvidence {
  readonly delivery?: WebhookDelivery
  readonly attempts?: readonly { readonly number: number; readonly at: number }[]
  readonly eventId: string
  readonly source: WebhookReceiptSource
  readonly protocol: string
  readonly runId: string
  readonly installationId: string
  readonly bindingId: string
  readonly outputId: string
  readonly bodySha256: string
  /** The event a github_v1 sender named; the body does not carry it. */
  readonly githubEvent: string | null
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

function isSeconds(value: unknown): value is number {
  return typeof value === 'number' && Number.isFinite(new Date(value * 1000).getTime())
}

function seconds(value: unknown): number {
  return isSeconds(value) ? value : invalid()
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
  if (raw.github_event !== undefined) {
    if (raw.cloud_event !== undefined) return invalid()
    return { ...delivery, githubEvent: eventLabel(raw.github_event) }
  }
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
    || (protocol === 'cloudevents_hmac_v1' && delivery.cloudEvent?.mode !== 'structured')
    || (delivery.githubEvent !== undefined && protocol !== 'github_v1')) return invalid()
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

// A name made only of fillers or zero-width characters would show as nothing.
const invisible = /[\p{Default_Ignorable_Code_Point}\p{White_Space}\u2800]/gu
// The colour codes of a Discord ansi block: escape, '[', digits and ';', then
// 'm'. Only such a whole code is removed; any other escape is dropped alone.
const colour = /\u001b\[[0-9;]*m/g

function sender(value: unknown) {
  if (value === null) return null
  const name = label(value)
  return name && name.replaceAll(invisible, '') ? name : null
}

function decodeFile(raw: unknown): ChatFile {
  if (!isRecord(raw)) return invalid()
  const { media_type: mediaType, bytes } = raw
  if (mediaType !== null && typeof mediaType !== 'string') return invalid()
  if (bytes !== null && (typeof bytes !== 'number' || !Number.isSafeInteger(bytes) || bytes < 0)) return invalid()
  return { name: sender(raw.name), mediaType: mediaType === null ? null : sanitizeConnectorLabel(mediaType), bytes }
}

function decodeFiles(raw: unknown): { readonly files?: readonly ChatFile[] } {
  if (raw === undefined) return {}
  if (!Array.isArray(raw)) return invalid()
  return { files: raw.map(decodeFile) }
}

type Presentation = 'feed' | 'full'

function displayText(raw: string, service: Channel, presentation: Presentation) {
  if (presentation === 'full') return receiptLines(raw.replaceAll(colour, ''))
  const plain = service === 'slack' ? slackText({ text: raw }, false).excerpt ?? raw : raw
  const line = sanitizeConnectorText(plain.replaceAll(colour, '').replaceAll(/\s+/g, ' ')).trim()
  return line.replaceAll(invisible, '') ? line : ''
}

function isDeliveryState(state: unknown): state is DeliveryState {
  return state === 'confirmed' || state === 'not_sent' || state === 'unconfirmed'
}

function decodeMessage(raw: unknown, service: Channel, kind: unknown, presentation: Presentation): ChatMessage {
  if (!isRecord(raw)) return invalid()
  if (raw.status === 'missing' || raw.status === 'withheld') return { status: raw.status }
  if (raw.status !== 'shown' || typeof raw.text !== 'string' || typeof raw.truncated !== 'boolean') return invalid()
  const writer = raw.writer
  if (writer !== 'sender' && writer !== 'keeper' && writer !== 'operator') return invalid()
  const name = sender(raw.author)
  const authorId = sender(raw.author_id)
  const text = displayText(raw.text, service, presentation)
  const replies = raw.bot_thread_replies
  const botThread = service === 'slack' && kind === 'message' && writer === 'sender' && presentation === 'feed'
    && Array.isArray(replies) && replies.every(isDeliveryState) ? { botThreadReplies: replies } : {}
  return { status: 'shown', author: name ?? authorId, authorId, text, truncated: raw.truncated, writer,
    ...botThread, ...decodeFiles(raw.attachments), ...decodeReceiptDocument(raw, isActivityId) }
}

function decodeReceipt(value: unknown, presentation: Presentation): Receipt {
  if (!isRecord(value)) return invalid()
  const { ts, service, kind, keeper, state, installation, http_status: http } = value
  if (typeof ts !== 'number' || seconds(ts) <= 0) return invalid()
  const hasUploads = value.uploads !== undefined || value.uploads_unreadable !== undefined
  if (hasUploads && kind !== 'reply' && kind !== 'post') return invalid()
  if (value.delivery !== undefined && (service !== 'webhook' || kind !== 'webhook_in')) return invalid()
  if (value.kept !== undefined && (value.kept !== true || kind !== 'webhook_in')) return invalid()
  const reserved = value.bot_thread_reserved
  if (reserved !== undefined && (kind !== 'message' || service !== 'slack' || value.message !== undefined
    || typeof reserved !== 'string' || !/^(?:0|[1-9][0-9]{0,12})\.[0-9]{6}$/.test(reserved))) return invalid()
  if (keeper !== null && (typeof keeper !== 'string' || !keeper.trim())) return invalid()
  const base = { id: id(value.id), ts, label: value.label === null ? null : label(value.label) }
  if (value.tenant_id != null && !isTenantChannel(service)) return invalid()
  // Do not merge a malformed identifier into another workspace by stripping
  // characters from it. A missing displayable id still leaves a valid receipt.
  const observed = value.tenant_id == null ? null : label(value.tenant_id)
  const tenantId = observed === value.tenant_id ? observed : null
  if (service === 'webhook') {
    if (!base.label || value.message !== undefined) return invalid()
    const receiptId = decodeReceiptId(value.receipt_id)
    const detail = decodeDetail(value.detail)
    const port = { ...base, service, keeper, installation: label(installation) ?? invalid(), detail } as const
    if (kind === 'webhook_in' && state === 'received' && http === null) {
      const inbound = { ...port, kind, state, http, receiptId, ...(value.kept === true && ({ kept: true } as const)) } as const
      if (value.delivery === undefined) return inbound
      const delivery = decodeDelivery(value.delivery)
      if (!receiptId || delivery.firstAt !== ts) return invalid()
      return { ...inbound, delivery }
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
  if (!isChannel(service)) return invalid()
  if (keeper === null || installation !== null || http !== null) return invalid()
  const chat = { ...base, keeper, service, http, tenantId,
    ...(value.message === undefined ? {} : { message: decodeMessage(value.message, service, kind, presentation) }) }
  if ((kind === 'message' || kind === 'ambient') && state === 'received') {
    return { ...chat, kind, state, ...(typeof reserved === 'string' ? { reservedBotTs: reserved } : {}) }
  }
  if ((kind === 'post' || kind === 'reply') && isDeliveryState(state)) {
    if (!hasUploads) return { ...chat, kind, state }
    if (service !== 'slack' && service !== 'discord') return invalid()
    if (value.uploads_unreadable !== undefined) {
      if (value.uploads_unreadable !== true || value.uploads !== undefined) return invalid()
      return { ...chat, kind, state, uploadsUnreadable: true }
    }
    return { ...chat, kind, state, uploads: decodeUploads(service, value.uploads) ?? invalid() }
  }
  return invalid()
}

function receiptSource(deliveryId: unknown, testSignal: unknown): WebhookReceiptSource {
  if (testSignal === false && typeof deliveryId === 'string') return { kind: 'sender', deliveryId }
  if (testSignal === false && deliveryId === null) return { kind: 'unnamed' }
  if (testSignal === true && deliveryId === null) return { kind: 'test_signal' }
  throw new Error('수신 영수증 delivery_id·test_signal 형식이 올바르지 않습니다.')
}

export function decodeWebhookReceiptEvidence(raw: unknown): WebhookReceiptEvidence {
  if (!isRecord(raw) || !('payload' in raw)) throw new Error('수신 영수증 형식을 확인할 수 없습니다.')
  const str = (key: string) => {
    const v = raw[key]
    if (typeof v !== 'string') throw new Error(`수신 영수증 ${key} 형식이 올바르지 않습니다.`)
    return v
  }
  const protocol = str('protocol')
  const githubEvent = raw.github_event
  if (githubEvent !== undefined && (protocol !== 'github_v1' || typeof githubEvent !== 'string' || !githubEvent)) {
    throw new Error('수신 영수증 github_event 형식이 올바르지 않습니다.')
  }
  return {
    ...decodeHistory(raw, protocol),
    githubEvent: githubEvent ?? null,
    eventId: str('event_id'),
    source: receiptSource(raw.delivery_id, raw.test_signal),
    protocol,
    runId: str('run_id'),
    installationId: str('installation_id'),
    bindingId: str('binding_id'),
    outputId: str('output_id'),
    bodySha256: str('body_sha256'),
    payload: raw.payload,
  }
}

/** The list keeps a row longer than the server keeps the webhook itself (`maintenance.webhook_retention_days`). */
export class WebhookGone extends Error {
  constructor() {
    super('원문을 볼 수 없습니다. 받은 웹훅의 원문은 설정한 기간이 지나면 지웁니다.')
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
    if (result.error.kind === 'not_found') throw new WebhookGone()
    throw new Error(result.error.message || '수신 영수증을 불러오지 못했습니다.')
  }
  if (result.value.eventId !== receiptId) throw new Error('요청한 수신 기록과 응답이 일치하지 않습니다.')
  return result.value
}

export const mentionFailures = {
  deadline: '채널 확인 시간이 초과됐습니다.',
  lookup_unavailable: 'Slack에서 채널 정보를 일시적으로 가져올 수 없었습니다.',
  lookup_refused: '채널 조회에 실패했습니다. Slack 앱의 채널 접근 권한과 참여 여부를 확인하세요.',
  unconfirmed: 'Slack 응답에서 멘션이 올라온 곳을 일반 채널이나 비공개 채널로 확인할 수 없었습니다.',
}

export interface SlackMentionCheck {
  readonly keeper: string
  readonly reason: keyof typeof mentionFailures
  readonly failedAt: number
  readonly receivedAt: number | null
}

// Optional live observations are not receipts. An unknown reason from a
// newer server must not hide the actual history or render raw error text.
function mentionChecks(raw: unknown[]): SlackMentionCheck[] {
  const checks: SlackMentionCheck[] = []
  for (const item of raw) {
    if (!isRecord(item)) continue
    const { keeper, reason, failed_at: failedAt, received_at: receivedAt } = item
    if (typeof keeper !== 'string' || !keeper.trim()
      || typeof reason !== 'string' || !Object.prototype.hasOwnProperty.call(mentionFailures, reason)
      || !isSeconds(failedAt) || failedAt <= 0
      || (receivedAt !== null && (!isSeconds(receivedAt) || receivedAt <= 0))) continue
    checks.push({ keeper, reason: reason as keyof typeof mentionFailures, failedAt, receivedAt })
  }
  return checks
}

export interface ActivityPage {
  readonly entries: readonly Receipt[]
  readonly next: string | null
  readonly slackMentionChecks?: readonly SlackMentionCheck[]
}

const historySchema = 'masc.external_activity.v1'

function decodePage(raw: unknown, schema: string, presentation: Presentation = 'feed'): ActivityPage {
  if (!isRecord(raw) || raw.schema !== schema || !Array.isArray(raw.entries)
    || raw.entries.length > ACTIVITY_PAGE_SIZE) return invalid()
  const entries = raw.entries.map(row => decodeReceipt(row, presentation))
  const next = raw.next === null ? null : id(raw.next)
  if (next !== null && next !== entries.at(-1)?.id) return invalid()
  if (new Set(entries.map(row => row.id)).size !== entries.length
    || entries.some((row, i) => i > 0 && row.ts > entries[i - 1]!.ts)) return invalid()
  return { entries, next }
}

export function decodeActivity(raw: unknown): ActivityPage {
  const page = decodePage(raw, historySchema)
  return isRecord(raw) && Array.isArray(raw.slack_mention_checks)
    ? { ...page, slackMentionChecks: mentionChecks(raw.slack_mention_checks) } : page
}

type ChatReceipt = Exclude<Receipt, { service: 'webhook' }>

export function decodeFullMessage(raw: unknown, expected: ChatReceipt): string | null {
  const page = decodePage(raw, historySchema, 'full')
  const row = page.entries[0]
  if (page.next !== null || page.entries.length !== 1 || !row
    || !isTenantChannel(row.service)
    || row.id !== expected.id || row.ts !== expected.ts || row.keeper !== expected.keeper
    || row.service !== expected.service || row.tenantId !== expected.tenantId || row.label !== expected.label
    || row.kind !== expected.kind || expected.message?.status !== 'shown') return invalid()
  const body = row.message
  if (body?.status !== 'shown') return null
  if (body.truncated || body.writer !== expected.message.writer || body.authorId !== expected.message.authorId
    || body.context?.kind !== expected.message.context?.kind || body.context?.id !== expected.message.context?.id) {
    return invalid()
  }
  return body.text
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

// The display decoder can trim a label or omit an unsafe tenant. Retain
// only one exact wire comparison key in the reader, never in a route or
// rendered receipt. The same Webhook port can cross authorized Keepers.
function wireSource(value: unknown): string {
  if (!isRecord(value)) return invalid()
  return JSON.stringify([value.service, value.installation, value.label,
    value.service === 'webhook' ? null : value.keeper, value.tenant_id ?? null])
}

export function receiptPrecedes(newer: Receipt, older: Receipt) {
  return newer.ts > older.ts || (newer.ts === older.ts && newer.id > older.id)
}

function ordered(rows: readonly Receipt[]) {
  return rows.every((item, i) => i === 0 || receiptPrecedes(rows[i - 1]!, item))
}

export function decodeLinkedPage(raw: unknown) {
  const page = decodeActivity(raw)
  if (!isRecord(raw) || !Array.isArray(raw.entries)) return invalid()
  const key = raw.entries.length ? wireSource(raw.entries[0]) : null
  if (!ordered(page.entries) || raw.entries.some(entry => wireSource(entry) !== key)) return invalid()
  return { ...page, wireSource: key }
}

export function decodeChannelPage(raw: unknown, earlierIds?: ReadonlySet<string>): ActivityPage {
  const page = decodeActivity(raw)
  if (!ordered(page.entries)
    || page.entries.some(row => row.service === 'webhook' || earlierIds?.has(row.id))) return invalid()
  return page
}
