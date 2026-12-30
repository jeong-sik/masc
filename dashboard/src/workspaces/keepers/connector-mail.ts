import { googleCollection, googleRows, googleSingle } from './connector-google'
import { asRecord, asString } from '../../lib/json-coerce'
import { isSecretJsonValue } from '../../components/primitives/structured-payload'
import {
  collection,
  date,
  hasError,
  list,
  recordedArgs,
  meta,
  nonnegativeInt,
  operations,
  serviceLink,
  single,
  type ConnectorFile,
  type ConnectorItem,
  type Registration,
  type Row,
  type Template,
} from './connector-model'
import { isCount } from '../../lib/type-guards'

export function gmailThreadLabel(tool: string) {
  switch (tool) {
    case 'gmail_label_thread': return { operation: '대화에 라벨 추가', request: '라벨 추가 요청' }
    case 'gmail_unlabel_thread': return { operation: '대화에서 라벨 제거', request: '라벨 제거 요청' }
    default: return undefined
  }
}

const gmailLabels = new Map([
  ['INBOX', '받은편지함'], ['SENT', '보낸편지함'], ['DRAFT', '임시보관'], ['IMPORTANT', '중요'],
  ['SPAM', '스팸'], ['TRASH', '휴지통'], ['CATEGORY_PERSONAL', '기본'], ['CATEGORY_PROMOTIONS', '프로모션'],
  ['CATEGORY_SOCIAL', '소셜'], ['CATEGORY_UPDATES', '업데이트'], ['CATEGORY_FORUMS', '포럼'],
])

type Segment =
  | { readonly format: 'text' | 'html'; readonly text: string }
  | { readonly format: 'missing'; readonly text?: never }
interface MailBody {
  readonly parts: readonly Segment[]
  readonly formatted?: readonly Segment[]
}

export interface Letter {
  readonly body?: MailBody
  readonly senderAddress?: string
  readonly recipientDetails?: string
  readonly starred: boolean
  readonly labels: readonly string[]
  readonly cc?: string
  readonly sent?: string
  readonly unread?: boolean
  readonly hasAttachment: boolean
}

function header(part: Row | null, key: string) {
  if (!Array.isArray(part?.headers)) return
  const entry = part.headers.find(raw => asString(asRecord(raw)?.name)?.toLowerCase() === key)
  return asString(asRecord(entry)?.value)
}

function contact(value: unknown) {
  const email = asRecord(asRecord(value)?.emailAddress)
  const name = asString(value) ?? asString(email?.name)
  const address = asString(email?.address)
  return { label: name ?? address, address: name && address !== name ? address : undefined }
}

function recipients(values: unknown) {
  const contacts = (Array.isArray(values) ? values : [values]).map(contact).filter(c => c.label)
  const label = contacts.map(c => c.label).join(', ')
  const details = contacts.some(c => c.address)
    ? contacts.map(c => c.address ? `${c.label} <${c.address}>` : c.label).join(', ') : undefined
  return { label, details }
}

function attachment(part: Row, body?: Row | null): ConnectorFile | undefined {
  const name = asString(part.filename) ?? asString(part.name)
  if (!name || hasError(part)) return
  const size = part.size_bytes ?? part.size ?? body?.size
  const bytes = typeof size === 'number' && Number.isSafeInteger(size) && size >= 0 ? size : undefined
  const inline = part.isInline === true || /^inline(?:\s*;|$)/i.test(header(part, 'content-disposition') ?? '')
  return { name, bytes, inline }
}

// null marks an unreadable body, distinct from an empty or omitted part.
function decodeText(body: Row) {
  if (typeof body.content === 'string' && body.content.trim()) return body.content
  const encoded = body.base64_url_content ?? body.data
  if (typeof encoded !== 'string') return
  if (encoded && !/^[A-Za-z0-9_-]+={0,2}$/.test(encoded)) return null
  try {
    const raw = atob(encoded.replaceAll('-', '+').replaceAll('_', '/'))
    if (body.size != null && body.size !== raw.length) return null
    const text = new TextDecoder('utf-8', { fatal: true }).decode(Uint8Array.from(raw, c => c.charCodeAt(0)))
    return isSecretJsonValue(text) ? undefined : text
  } catch { return null }
}

function bodyViews(plain?: string, markup?: string, mime?: MailBody): MailBody | undefined {
  // A flat field can complement a single MIME part, never replace an ordered group.
  if (mime) {
    if ((!plain && !markup) || mime.parts.length > 1 || (mime.formatted?.length ?? 0) > 1) return mime
    const part = mime.parts[0]
    if (part?.format === 'text') plain ??= part.text
    markup ??= part?.format === 'html' ? part.text : mime.formatted?.[0]?.text
  }
  const rich: Segment[] | undefined = markup ? [{ format: 'html', text: markup }] : undefined
  if (plain) return { parts: [{ format: 'text', text: plain }], formatted: rich }
  return rich && { parts: rich }
}

// Only alternatives represent the same content. Keep mixed siblings in
// both views, with each segment's own rendering rules.
function multipart(children: MailBody[], alternative: boolean): MailBody | undefined {
  if (children.length < 2) return children[0]
  if (alternative) {
    const normal = children.find(child => child.parts.some(p => p.format === 'text'))
      ?? children.find(child => child.parts.some(p => p.format === 'html')) ?? children[0]!
    const rich = children.find(child => child.formatted || child.parts.some(p => p.format === 'html'))
    return !rich || rich === normal ? normal : { parts: normal.parts, formatted: rich.formatted ?? rich.parts }
  }
  return {
    parts: children.flatMap(c => c.parts),
    formatted: children.some(c => c.formatted) ? children.flatMap(c => c.formatted ?? c.parts) : undefined,
  }
}

function messageParts(payload: Row | null) {
  const files: ConnectorFile[] = []
  let unnamed = false
  function read(part: Row | null): MailBody | undefined {
    if (!part || hasError(part)) return
    const body = asRecord(part.body)
    if (hasError(body)) return
    const file = attachment(part, body)
    if (file) { files.push(file); return }
    if (/^attachment(?:\s*;|$)/i.test(header(part, 'content-disposition') ?? '')
      || body?.attachment_id || body?.attachmentId) {
      unnamed = true
      return
    }
    const mime = asString(part.mime_type ?? part.mimeType)?.split(';')[0]?.trim().toLowerCase()
    if ((!mime || mime.startsWith('multipart/')) && Array.isArray(part.parts)) {
      const children: MailBody[] = []
      for (const raw of part.parts) {
        const child = read(asRecord(raw))
        if (child) children.push(child)
      }
      return multipart(children, mime === 'multipart/alternative')
    }
    if (!body || (mime !== 'text/plain' && mime !== 'text/html')) return
    const text = decodeText(body)
    if (text === null) return { parts: [{ format: 'missing' }] }
    return mime === 'text/plain' ? bodyViews(bodyText(text)) : bodyViews(undefined, asString(text))
  }
  const body = read(payload)
  return { body: body?.parts.some(p => p.format !== 'missing') ? body : undefined, files, unnamed }
}

function sentTime(row: Row) {
  const ms = asString(row.internal_date ?? row.internalDate)
  const parsed = ms && /^\d+$/.test(ms) ? new Date(Number(ms)) : null
  if (parsed && Number.isFinite(parsed.getTime())) return parsed.toISOString()
  return asString(row.email_ts ?? row.date ?? row.created_at ?? row.receivedDateTime)
}

function bodyText(value: unknown) {
  return typeof value === 'string' && value.trim() ? value : undefined
}

function email(service: 'gmail' | 'resend' | 'microsoft', draft = false) {
  return (row: Row, envelope: Row | null): ConnectorItem | null => {
    const payload = asRecord(row.payload)
    const outlook = asRecord(row.body)
    if (!asString(row.id) || hasError(payload) || hasError(outlook)) return null
    const from = contact(asString(row.sender) ?? asString(row.from_) ?? row.from ?? row.sender)
    const to = recipients(row.toRecipients ?? row.to)
    const cc = recipients(row.ccRecipients ?? row.cc)
    const subject = asString(row.subject) ?? header(payload, 'subject') ?? asString(row.display_title)
    const gmail = service === 'gmail' ? messageParts(payload) : undefined
    const kind = asString(outlook?.contentType)?.toLowerCase()
    const plain = bodyText(row.plaintextBody) ?? bodyText(row.text)
      ?? (kind === 'text' ? bodyText(outlook?.content) : undefined)
    const markup = asString(row.htmlBody) ?? asString(row.html)
      ?? (kind === 'html' ? asString(outlook?.content) : undefined)
    const body = bodyViews(plain, markup, gmail?.body)
    const readable = body?.parts.filter(p => p.format !== 'missing')
    const text = readable?.filter(p => p.format === 'text').map(p => p.text).join('\n\n') || undefined
    const htmlOnly = !text && readable?.length === 1 ? readable[0]?.text : undefined
    const excerpt = asString(row.snippet) ?? asString(row.bodyPreview) ?? text
    const sender = from.label ?? header(payload, 'from')
    if (!draft && !subject && !sender && !excerpt && !body && !gmail?.unnamed && !gmail?.files.length) return null
    const href = service === 'gmail' ? serviceLink(row.display_url ?? row.viewUrl ?? envelope?.viewUrl, 'mail.google.com')
      : service === 'microsoft' ? serviceLink(row.webLink, 'outlook.office.com', 'outlook.office365.com', 'outlook.live.com')
        : serviceLink(row.url, 'resend.com')
    const expanded = Array.isArray(row.attachments)
      ? row.attachments.flatMap(raw => { const file = asRecord(raw); return file ? attachment(file) ?? [] : [] }) : []
    const files = expanded.length ? expanded : gmail?.files ?? []
    if (gmail && Array.isArray(row.inline_images)) {
      for (const image of row.inline_images) {
        const part = asRecord(image)
        const file = part && attachment(part)
        if (file) files.push({ ...file, inline: true })
      }
    }
    const hasAttachment = !!gmail?.unnamed || (!files.length && (row.has_attachment === true || row.hasAttachments === true))
    const values = row.labels ?? row.label_ids ?? row.labelIds ?? row.categories
    const labels = Array.isArray(values) ? values.flatMap(raw => asString(raw) ?? []) : []
    const tags = gmail ? labels.filter(label => label !== 'UNREAD' && label !== 'STARRED')
      .map(label => gmailLabels.get(label) ?? label) : labels
    if (draft && !tags.includes(gmailLabels.get('DRAFT')!)) tags.unshift(gmailLabels.get('DRAFT')!)
    const starred = !!gmail && labels.includes('STARRED')
    const read = row.is_read ?? row.isRead
    const unread = typeof read === 'boolean' ? !read : gmail && labels.includes('UNREAD') ? true : undefined
    const sent = sentTime(row) ?? header(payload, 'date')
    return {
      kind: 'mail', title: subject ?? (draft ? '임시 메일' : '제목 없음'), href, excerpt, files,
      bodyText: text ?? htmlOnly, bodyFormat: htmlOnly ? 'html' : undefined,
      textLabel: body ? '메일 본문' : '메일 미리보기',
      mail: {
        body, labels: tags, sent, unread, starred, hasAttachment,
        senderAddress: from.address, recipientDetails: to.details,
        cc: cc.details ?? (cc.label || header(payload, 'cc')),
      },
      metadata: meta({
        sender, recipient: to.label || header(payload, 'to'),
        messages: nonnegativeInt(envelope?.messageCount),
        attachments: hasAttachment ? '첨부 있음' : files.length ? String(files.length) : undefined,
        status: row.last_event ?? (unread === undefined ? undefined : unread ? '읽지 않음' : '읽음'),
        updated: date(sent), labels: (starred ? ['별표', ...tags] : tags).join(', '),
      }),
    }
  }
}

const gmail = email('gmail')
const policyLabels = new Map([
  ['SPAM', '스팸'], ['CONFIDENTIAL', '기밀'], ['ENCRYPTED', '암호화'],
  ['SUSPICIOUS_SENDER', '발신자 보호 정책'], ['SUSPICIOUS_CONTENT', '콘텐츠 보호 정책'],
  ['PROMPT_INJECTION_SUSPECTED', '콘텐츠 보호 정책'], ['DATA_PROTECTION_POLICY', '데이터 보호 정책'],
])

// Gmail counts omitted items per reason. These are lower bounds, never a
// continuation or a reason to retry. Keep unrecognized reasons out of the UI.
function gmailExclusions(row: Row) {
  const omitted = asRecord(row.omittedContent)
  if (!omitted) return
  if (!Array.isArray(omitted.omittedReasonCounts)) return {}
  let minimum = 0
  const reasons = new Set<string>()
  const codes = new Set<string>()
  for (const entry of omitted.omittedReasonCounts) {
    const reason = asRecord(entry)
    const count = reason?.omittedCount
    const code = reason?.reason
    if (!isCount(count) || typeof code !== 'string' || codes.has(code) || !isCount(minimum + count)) return {}
    codes.add(code)
    minimum += count
    const label = policyLabels.get(code)
    if (label && count) reasons.add(label)
  }
  return minimum > 0 ? { minimum, reasons: [...reasons] } : {}
}

const threadSearch: Template['decode'] = (_, envelope, input) => {
  if (!envelope) return null
  const excluded = gmailExclusions(envelope)
  const raw = asString(envelope.resultCountEstimate)
  // Google reports a lower bound as an int64 string. It is independent of
  // the number of messages we render and does not imply a continuation.
  const minimum = raw && /^[1-9]\d*$/.test(raw) ? raw : undefined
  const threads = googleRows(envelope, 'threads', [
    ...(excluded ? ['omittedContent'] : []), ...(minimum || raw === '0' ? ['resultCountEstimate'] : []),
  ])
  if (!Array.isArray(threads)) return null
  const idsOnly = recordedArgs(input)?.view === 'THREAD_VIEW_IDS_ONLY'
  const items: ConnectorItem[] = []
  for (const raw of threads) {
    const thread = asRecord(raw)
    if (!thread || hasError(thread)) return null
    if (idsOnly && !Object.hasOwn(thread, 'messages')) {
      const id = asString(thread.id)
      if (!id || id === '[REDACTED]' || isSecretJsonValue(id)) return null
      items.push({ kind: 'reference', title: '대화 ' + id, href: null, metadata: {} })
      continue
    }
    const messages = list(thread.messages, gmail, thread)
    if (!messages?.items.length) return null
    for (const message of messages.items) items.push(message)
  }
  return { kind: 'list', items, note: minimum ? '검색된 대화 최소 ' + minimum + '건' : undefined,
    page: excluded || (minimum && !items.length) ? { more: false, incomplete: false, excluded } : undefined }
}

const draftMessage = email('gmail', true)
function draft(row: Row, envelope: Row | null) {
  if (row.id != null && row.draft_id != null && row.id !== row.draft_id) return null
  const files = Array.isArray(row.attachment_filenames) ? row.attachment_filenames.map(filename => ({ filename })) : undefined
  return draftMessage({ ...row, id: row.id ?? row.draft_id, attachments: row.attachments ?? files }, envelope)
}
const drafts: Template['decode'] = (_, row) => {
  if (!row) return null
  const excluded = gmailExclusions(row)
  const missing = row.unavailable_draft_count
  const entries = list(googleRows(row, 'drafts', [
    ...(excluded ? ['omittedContent'] : []), ...(isCount(missing) ? ['unavailable_draft_count'] : []),
  ]), draft)
  const note = isCount(missing) && missing > 0 ? '임시 메일 ' + missing + '건의 요약을 읽지 못했습니다.' : undefined
  return entries && { ...entries, note, page: excluded || note ? {
    more: false, incomplete: false, excluded: excluded ? { ...excluded, drafts: true } : undefined,
  } : undefined }
}

function label(row: Row): ConnectorItem | null {
  const title = asString(row.name)
  if (!title || !asString(row.labelId ?? row.id) || (row.labelId && row.id && row.labelId !== row.id)) return null
  return { kind: 'reference', title, href: null, metadata: meta({
    type: row.labelType ?? row.type, messages: nonnegativeInt(row.messagesTotal), unread: nonnegativeInt(row.messagesUnread),
  }) }
}

function filter(row: Row): ConnectorItem | null {
  const criteria = asRecord(row.criteria)
  const action = asRecord(row.action)
  if (!asString(row.id) || !criteria || hasError(criteria) || !action || hasError(action)) return null
  const words = (raw: unknown): string[] | null => {
    if (raw === undefined) return []
    return Array.isArray(raw) && raw.every(value => !!asString(value)) ? raw : null
  }
  const required = words(criteria.containWords)
  const excluded = words(criteria.doesNotContainWords)
  const add = words(action.addLabelIds)
  const remove = words(action.removeLabelIds)
  if (!required || !excluded || !add || !remove) return null
  const conditions = [
    asString(criteria.query), required.length && '포함 ' + required.join(' 또는 '),
    excluded.length && '제외 ' + excluded.join(', '),
    typeof criteria.hasAttachment === 'boolean' && (criteria.hasAttachment ? '첨부 있음' : '첨부 없음'),
    isCount(criteria.size) && asString(criteria.sizeComparison) && criteria.size + ' B ' + criteria.sizeComparison,
  ].filter(Boolean).join(' · ')
  const labels = (ids: string[], mark: string) => ids.map(id => mark + (gmailLabels.get(id) ?? id))
  const updates = [...labels(add, '+ '), ...labels(remove, '− ')]
  if (!updates.length) return null
  return { kind: 'reference', title: asString(criteria.subject) ?? '메일 필터', href: null,
    excerpt: conditions || undefined, metadata: meta({
      sender: criteria.from, recipient: criteria.to, labels: updates.join(' · '),
    }) }
}

export const mailTemplates: Registration[] = [
  ...operations('gmail', ['get_draft'], '임시 메일', googleSingle('draftId', draft, 'draft_id')),
  ...operations('gmail', ['list_drafts'], '임시보관함', drafts),
  ...operations('gmail', ['list_filters'], '필터', googleCollection('filters', filter)),
  ...operations('gmail', ['list_labels'], '라벨', googleCollection('labels', label)),
  ...operations('gmail', ['get_message', 'read_email'], '메일', single(gmail)),
  ...operations('gmail', ['list_messages', 'search_messages', 'get_thread', 'read_email_thread'], '메일 목록', collection('messages', gmail)),
  ...operations('gmail', ['search_emails'], '메일 검색', collection('emails', gmail)),
  ...operations('gmail', ['search_threads'], '대화 검색', threadSearch),
  ...operations('resend', ['list_emails'], '발송 내역', collection('data', email('resend'))),
  ...operations('resend', ['get_email'], '발송 메일', single(email('resend'))),
  ...operations('microsoft', ['list_messages', 'search_messages'], 'Outlook', collection('value', email('microsoft'))),
  ...operations('microsoft', ['get_message'], 'Outlook', single(email('microsoft'))),
]
