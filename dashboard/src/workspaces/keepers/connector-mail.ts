import { asRecord, asString } from '../../lib/json-coerce'
import { isSecretJsonValue } from '../../components/primitives/structured-payload'
import {
  collection, date, hasError, list, meta, nonnegativeInt, operations, serviceLink, single,
  type ConnectorFile, type ConnectorItem, type Registration, type Row, type Template,
} from './connector-model'

export interface Letter {
  readonly formatted?: string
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

function recipients(values: unknown) {
  if (!Array.isArray(values)) return asString(values)
  return values.map(value => {
    const contact = asRecord(asRecord(value)?.emailAddress)
    return asString(value) ?? asString(contact?.name) ?? asString(contact?.address)
  }).filter(Boolean).join(', ')
}

function attachment(part: Row, body?: Row | null): ConnectorFile | undefined {
  const name = asString(part.filename) ?? asString(part.name)
  if (!name || hasError(part)) return
  const size = part.size_bytes ?? part.size ?? body?.size
  const bytes = typeof size === 'number' && Number.isSafeInteger(size) && size >= 0 ? size : undefined
  const inline = part.isInline === true || /^inline(?:\s*;|$)/i.test(header(part, 'content-disposition') ?? '')
  return { name, bytes, inline }
}

function decodeText(body: Row) {
  if (typeof body.content === 'string' && body.content.trim()) return body.content
  const encoded = body.base64_url_content ?? body.data
  if (typeof encoded !== 'string' || !/^[A-Za-z0-9_-]+={0,2}$/.test(encoded)) return
  try {
    const raw = atob(encoded.replaceAll('-', '+').replaceAll('_', '/'))
    if (body.size != null && body.size !== raw.length) return
    const text = new TextDecoder('utf-8', { fatal: true }).decode(Uint8Array.from(raw, c => c.charCodeAt(0)))
    return isSecretJsonValue(text) ? undefined : text
  } catch { return }
}

// The normalized Gmail connector returns body.content. The REST shape
// uses body.data. A named part or an attachment is never message text.
function messageParts(payload: Row | null) {
  const pending = payload ? [payload] : []
  const files: ConnectorFile[] = []
  let plain: string | undefined, markup: string | undefined
  while (pending.length) {
    const part = pending.pop()!
    const body = asRecord(part.body)
    if (hasError(part) || hasError(body)) continue
    const file = attachment(part, body)
    if (file) { files.push(file); continue }
    if (/^attachment(?:\s*;|$)/i.test(header(part, 'content-disposition') ?? '')
      || body?.attachment_id || body?.attachmentId) continue
    const mime = asString(part.mime_type ?? part.mimeType)?.split(';')[0]?.trim().toLowerCase()
    if ((!mime || mime.startsWith('multipart/')) && Array.isArray(part.parts)) {
      for (let i = part.parts.length - 1; i >= 0; i--) {
        const child = asRecord(part.parts[i])
        if (child) pending.push(child)
      }
    }
    if (!body) continue
    if (mime === 'text/plain' && !plain?.trim()) plain = decodeText(body)
    if (mime === 'text/html' && !markup?.trim()) markup = decodeText(body)
  }
  return { plain, markup, files }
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

function email(service: 'gmail' | 'resend' | 'microsoft') {
  return (row: Row, envelope: Row | null): ConnectorItem | null => {
    const payload = asRecord(row.payload)
    const outlook = asRecord(row.body)
    if (!asString(row.id) || hasError(payload) || hasError(outlook)) return null
    const from = asRecord(asRecord(row.from)?.emailAddress)
    const subject = asString(row.subject) ?? header(payload, 'subject') ?? asString(row.display_title)
    const gmail = service === 'gmail' ? messageParts(payload) : undefined
    const kind = asString(outlook?.contentType)?.toLowerCase()
    const plain = bodyText(row.plaintextBody) ?? bodyText(row.text) ?? bodyText(gmail?.plain)
      ?? (kind === 'text' ? bodyText(outlook?.content) : undefined)
    const markup = asString(row.htmlBody) ?? asString(row.html) ?? asString(gmail?.markup)
      ?? (kind === 'html' ? asString(outlook?.content) : undefined)
    const excerpt = asString(row.snippet) ?? asString(row.bodyPreview) ?? plain
    const sender = asString(row.sender) ?? asString(row.from_) ?? asString(row.from) ?? asString(from?.name)
      ?? asString(from?.address) ?? header(payload, 'from')
    if (!subject && !sender && !excerpt) return null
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
    const values = row.labels ?? row.label_ids ?? row.labelIds ?? row.categories
    const labels = Array.isArray(values) ? values.flatMap(raw => asString(raw) ?? []) : []
    const read = row.is_read ?? row.isRead
    const unread = typeof read === 'boolean' ? !read : labels.includes('UNREAD') ? true : undefined
    const sent = sentTime(row) ?? header(payload, 'date')
    return {
      kind: 'mail', title: subject ?? '제목 없음', href, excerpt, files,
      bodyText: plain ?? markup, bodyFormat: !plain && markup ? 'html' : undefined,
      textLabel: plain || markup ? '메일 본문' : '메일 미리보기',
      mail: {
        formatted: plain ? markup : undefined,
        labels: labels.filter(label => label !== 'UNREAD'), sent, unread,
        hasAttachment: row.has_attachment === true || row.hasAttachments === true,
        cc: recipients(row.ccRecipients ?? row.cc) || header(payload, 'cc'),
      },
      metadata: meta({
        sender, recipient: recipients(row.toRecipients ?? row.to) || header(payload, 'to'),
        messages: nonnegativeInt(envelope?.messageCount), attachments: files.length ? String(files.length) : undefined,
        status: row.last_event ?? (unread === undefined ? undefined : unread ? '읽지 않음' : '읽음'),
        updated: date(sent), labels: labels.join(', '),
      }),
    }
  }
}

const gmail = email('gmail')
const threadSearch: Template['decode'] = (_, envelope) => {
  if (!Array.isArray(envelope?.threads)) return null
  const items: ConnectorItem[] = []
  for (const raw of envelope.threads) {
    const thread = asRecord(raw)
    if (!thread || hasError(thread)) return null
    const messages = list(thread.messages, gmail, thread)
    if (!messages?.items.length) return null
    for (const message of messages.items) items.push(message)
  }
  return { kind: 'list', items }
}

export const mailTemplates: Registration[] = [
  ...operations('gmail', ['get_message', 'read_email'], '메일', single(gmail)),
  ...operations('gmail', ['list_messages', 'search_messages', 'get_thread', 'read_email_thread'], '메일 목록', collection('messages', gmail)),
  ...operations('gmail', ['search_emails'], '메일 검색', collection('emails', gmail)),
  ...operations('gmail', ['search_threads'], '대화 검색', threadSearch),
  ...operations('resend', ['list_emails'], '발송 내역', collection('data', email('resend'))),
  ...operations('resend', ['get_email'], '발송 메일', single(email('resend'))),
  ...operations('microsoft', ['list_messages', 'search_messages'], 'Outlook', collection('value', email('microsoft'))),
  ...operations('microsoft', ['get_message'], 'Outlook', single(email('microsoft'))),
]
