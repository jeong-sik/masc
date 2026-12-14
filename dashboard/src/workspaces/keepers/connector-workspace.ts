import { asRecord, asString } from '../../lib/json-coerce'
import { portraitSource, resultImage } from './connector-media'
import {
  collection, date, hasError, list, meta, nonnegativeInt, operations, serviceLink, single,
  type ConnectorItem, type ConnectorPerson, type Registration, type Row, type Template,
} from './connector-model'

function sentAt(value: unknown): string | undefined {
  const text = asString(value)
  if (!text || !/^\d+(?:\.\d+)?$/.test(text)) return undefined
  const [seconds, fraction] = text.split('.')
  const time = new Date(Number(seconds) * 1000)
  if (!Number.isFinite(time.getTime())) return undefined
  return time.toISOString().replace('.000Z', fraction ? `.${fraction}Z` : 'Z')
}

function slackSender(row: Row): ConnectorPerson | undefined {
  const user = asRecord(row.user)
  const userId = asString(user?.id) ?? asString(row.user)
  const compatible = (a: unknown, b: unknown) => a == null || b == null || a === b
  const candidate = asRecord(row.user_profile) ?? asRecord(user?.profile)
  const profile = !hasError(user) && !hasError(candidate) && compatible(userId, candidate?.id)
    && compatible(userId, candidate?.user_id) ? candidate : null
  const botProfile = asRecord(row.bot_profile)
  const bot = !candidate && !hasError(botProfile) && compatible(userId, botProfile?.user_id)
    && compatible(row.bot_id, botProfile?.id) ? botProfile : null
  const name = asString(profile?.display_name) ?? asString(profile?.real_name)
    ?? asString(bot?.name) ?? asString(user?.name) ?? asString(row.username) ?? asString(row.user)
  if (!name || name === '[REDACTED]') return
  const photos = profile ?? asRecord(bot?.icons)
  const avatar = photos && !hasError(photos) ? portraitSource([
    photos?.image_72, photos?.image_48, photos?.image_64, photos?.image_36, photos?.image_32,
    photos?.image_24, photos?.image_192, photos?.image_512, photos?.image_original,
  ], value => resultImage(value, 'avatars.slack-edge.com', 'a.slack-edge.com')) : undefined
  return { field: 'sender', name, avatar }
}

function slackMessage(row: Row, envelope: Row | null): ConnectorItem | null {
  const text = asString(row.text)
  const sender = slackSender(row)
  const files = Array.isArray(row.files) ? row.files.flatMap(raw => {
    const file = asRecord(raw)
    const name = asString(file?.title) ?? asString(file?.name)
    if (!name || !file || hasError(file)) return []
    const href = serviceLink(file.permalink, '.slack.com') ?? undefined
    const thumbnail = resultImage(file.thumb_360 ?? file.thumb_160, 'files.slack.com')
    return [{ name, href, thumbnail }]
  }) : []
  const reactions = Array.isArray(row.reactions) ? row.reactions.flatMap(raw => {
    const reaction = asRecord(raw)
    const name = asString(reaction?.name)
    const count = nonnegativeInt(reaction?.count)
    return name && count !== undefined ? [{ name, count: Number(count) }] : []
  }) : []
  const room = row.channel ?? envelope?.channel
  const channel = asString(asRecord(room)?.name) ?? asString(room)
  if ((!text && !files.length) || !(sender || channel || asString(row.ts))) return null
  const timestamp = sentAt(row.ts)
  return {
    kind: 'message', title: sender?.name ?? '메시지', href: serviceLink(row.permalink, '.slack.com'),
    people: sender ? [sender] : [], files, reactions,
    metadata: meta({
      channel: channel && '#' + channel.replace(/^#/, ''), updated: timestamp ? undefined : date(row.timestamp),
      replies: nonnegativeInt(row.reply_count), attachments: files.length ? String(files.length) : undefined,
    }),
    excerpt: text, timestamp,
  }
}

// The public search connector also produces a labelled transcript. Only
// accept a complete set of message blocks. Never turn message links into
// actions, and do not display the query, sender address, IDs or cursor.
function slackTranscript(text: string) {
  const [header, ...blocks] = text.replaceAll('\r\n', '\n').trim().split(/^### Result /m)
  const count = header?.match(/^# Search Results for: [^\n]+\n+## Messages \((\d+) results?\)\s*$/)?.[1]
  if (Number(count) !== blocks.length) return null
  const items: ConnectorItem[] = []
  for (const block of blocks) {
    const [position, room, from, when, stamp, link, label, ...lines] = block.trimEnd().split('\n')
    if (position !== `${items.length + 1} of ${blocks.length}` || !room?.startsWith('Channel: #')
      || !from?.startsWith('From: ') || !when?.startsWith('Time: ') || !stamp?.startsWith('Message_ts: ')
      || label?.trimEnd() !== 'Text:') return null
    const target = link?.match(/^Permalink: \[[^\]]+\]\(([^\s]+)\)$/)?.[1]
    if (!target) return null
    if (lines.at(-1) === '---') lines.pop()
    while (lines.at(-1) === '') lines.pop()
    if (!lines.every(line => line === '>' || line.startsWith('> '))) return null
    const sender = from.slice('From: '.length).split(/\(ID:|</, 1)[0]?.trim()
    const message = slackMessage({
      channel: room.slice('Channel: '.length).split(' (ID:', 1)[0],
      username: sender && !/[@>]/.test(sender) ? sender : undefined,
      ts: stamp.slice('Message_ts: '.length), permalink: target,
      text: lines.map(line => line.slice(2)).join('\n'),
    }, null)
    if (!message?.timestamp) return null
    items.push(message)
  }
  return items.length ? { kind: 'list' as const, items } : null
}

const slackMessages: Template['decode'] = (value, envelope) => {
  if (typeof envelope?.results === 'string' && envelope.messages == null && envelope.matches == null) {
    return slackTranscript(envelope.results)
  }
  const messages = asRecord(envelope?.messages)
  if (hasError(messages)) return null
  return list(Array.isArray(value) ? value : messages?.matches ?? envelope?.messages ?? envelope?.matches, slackMessage, envelope)
}

function task(row: Row): ConnectorItem | null {
  const title = asString(row.name)
  if (!title || !asString(row.gid)) return null
  const account = asRecord(row.assignee)
  const name = asString(account?.name)
  const assignee = !hasError(account) && name !== '[REDACTED]' ? name : undefined
  const photo = asRecord(account?.photo)
  const avatar = assignee && photo && !hasError(photo) ? portraitSource([
    photo?.image_60x60, photo?.image_36x36, photo?.image_128x128, photo?.image_27x27, photo?.image_21x21,
  ], value => resultImage(value, 'app.asana.com', '.asanausercontent.com')) : undefined
  return {
    kind: 'task', title, href: serviceLink(row.permalink_url, 'app.asana.com'),
    people: assignee ? [{ field: 'assignee', name: assignee, avatar }] : [],
    metadata: meta({
      status: typeof row.completed === 'boolean' ? row.completed ? '완료' : '미완료' : undefined,
      assignee, due: date(row.due_on ?? row.due_at), updated: date(row.modified_at),
    }),
    excerpt: asString(row.notes),
  }
}

function notionPage(row: Row): ConnectorItem | null {
  const props = Object.values(asRecord(row.properties) ?? {})
  const titleField = props.map(asRecord).find(field => field?.type === 'title')
  const parts = row.title ?? titleField?.title
  const title = asString(parts) ?? (Array.isArray(parts)
    ? asString(parts.map(part => asString(asRecord(part)?.plain_text, '')).join('')) : undefined)
  const href = serviceLink(row.url, 'notion.so', '.notion.so', '.notion.site')
  if (!title || !(asString(row.id) || href)) return null
  const people: ConnectorPerson[] = []
  const addPerson = (field: 'author' | 'editor', raw: unknown) => {
    const person = asRecord(raw)
    const name = asString(person?.name)
    if (!name || name === '[REDACTED]' || hasError(person)) return
    const avatar = resultImage(person?.avatar_url, 'notion.so', '.notion.so', '.notion-static.com', '.notionusercontent.com')
    people.push({ field, name, avatar })
  }
  addPerson('author', row.created_by)
  addPerson('editor', row.last_edited_by)
  return {
    kind: 'page', title, href, people,
    titleEmoji: asRecord(row.icon)?.type === 'emoji' ? asString(asRecord(row.icon)?.emoji) : undefined,
    metadata: meta({
      type: row.object ?? row.type, updated: date(row.last_edited_time ?? row.timestamp),
      author: people.find(p => p.field === 'author')?.name, editor: people.find(p => p.field === 'editor')?.name,
    }),
    excerpt: asString(row.highlight) ?? asString(row.text), bodyText: asString(row.text),
    textLabel: asString(row.text) ? '문서 내용' : '검색 발췌',
  }
}

function messageHeader(row: Row, name: string) {
  const headers = asRecord(row.payload)?.headers
  if (!Array.isArray(headers)) return undefined
  const match = headers.find(raw => asString(asRecord(raw)?.name)?.toLowerCase() === name)
  return asString(asRecord(match)?.value)
}

function recipients(values: unknown) {
  if (!Array.isArray(values)) return asString(values)
  return values.map(value => {
    const contact = asRecord(asRecord(value)?.emailAddress)
    return asString(value) ?? asString(contact?.name) ?? asString(contact?.address)
  }).filter(Boolean).join(', ')
}

function email(service: 'gmail' | 'resend' | 'microsoft') {
  return (row: Row, envelope: Row | null): ConnectorItem | null => {
    const from = asRecord(asRecord(row.from)?.emailAddress)
    const subject = asString(row.subject) ?? messageHeader(row, 'subject')
    const plain = asString(row.plaintextBody) ?? asString(row.text)
    const excerpt = asString(row.snippet) ?? asString(row.bodyPreview) ?? plain
    const sender = asString(row.sender) ?? asString(row.from) ?? asString(from?.name)
      ?? asString(from?.address) ?? messageHeader(row, 'from')
    if (!asString(row.id) || !(subject || sender || excerpt)) return null
    const href = service === 'gmail' ? serviceLink(row.viewUrl ?? envelope?.viewUrl, 'mail.google.com')
      : service === 'microsoft' ? serviceLink(row.webLink, 'outlook.office.com', 'outlook.office365.com', 'outlook.live.com')
        : serviceLink(row.url, 'resend.com')
    return {
      kind: 'mail', title: subject ?? '제목 없음', href, excerpt, bodyText: plain,
      files: Array.isArray(row.attachments) ? row.attachments.flatMap(raw => {
        const file = asRecord(raw)
        const name = asString(file?.filename) ?? asString(file?.name)
        return name && !hasError(file) ? [{ name }] : []
      }) : [],
      textLabel: plain ? '메일 본문' : '메일 미리보기',
      metadata: meta({
        sender, recipient: recipients(row.toRecipients ?? row.to) || messageHeader(row, 'to'),
        messages: nonnegativeInt(envelope?.messageCount),
        attachments: Array.isArray(row.attachments) && row.attachments.length
          ? String(row.attachments.length) : undefined,
        status: row.last_event ?? (typeof row.isRead === 'boolean' ? row.isRead ? '읽음' : '읽지 않음' : undefined),
        updated: date(row.date ?? row.created_at ?? row.receivedDateTime) ?? messageHeader(row, 'date'),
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

function event(row: Row): ConnectorItem | null {
  const title = asString(row.summary)
  const start = asRecord(row.start)
  const end = asRecord(row.end)
  if (!title || !asString(row.id) || !asString(start?.date ?? start?.dateTime)) return null
  return {
    kind: 'event', title, href: serviceLink(row.htmlLink, 'calendar.google.com', 'www.google.com'),
    metadata: meta({
      start: start?.date ?? start?.dateTime, end: end?.dateTime, endExclusive: end?.date, location: row.location,
      organizer: asRecord(row.organizer)?.displayName, status: row.status,
      guests: Array.isArray(row.attendees) ? row.attendees.map(entry =>
        asString(asRecord(entry)?.displayName)).filter(Boolean).join(', ') : undefined,
    }),
    excerpt: asString(row.description),
  }
}

function searchHit(row: Row): ConnectorItem | null {
  const title = asString(row.title)
  const url = asString(row.link)
  if (!title || !url) return null
  return {
    kind: 'reference', title, href: serviceLink(url, 'www.google.com', 'docs.google.com', 'drive.google.com'),
    metadata: meta({ space: row.displayLink }), excerpt: asString(row.snippet),
  }
}

export const workspaceTemplates: Registration[] = [
  ...operations('slack', ['search_messages', 'slack_search_public', 'slack_search_public_and_private',
    'slack_read_channel', 'slack_read_thread', 'conversations_history', 'conversations_replies'], '메시지', slackMessages),
  ...operations('asana', ['get_tasks', 'get_my_tasks', 'search_tasks', 'list_tasks', 'asana_search_tasks'], '작업',
    (value, envelope) => list(envelope?.data ?? envelope?.tasks ?? value, task)),
  ...operations('asana', ['get_task', 'asana_get_task'], '작업 상세', (value, envelope) => list([envelope?.data ?? value], task)),
  ...operations('notion', ['notion-search', 'search', 'API-post-search'], '검색', collection('results', notionPage)),
  ...operations('notion', ['notion-fetch', 'get_page', 'API-retrieve-a-page'], '페이지', single(notionPage)),
  ...operations('gmail', ['get_message'], '메일', single(gmail)),
  ...operations('gmail', ['list_messages', 'search_messages', 'get_thread'], '메일 목록', collection('messages', gmail)),
  ...operations('gmail', ['search_threads'], '대화 검색', threadSearch),
  ...operations('resend', ['list_emails'], '발송 내역', collection('data', email('resend'))),
  ...operations('resend', ['get_email'], '발송 메일', single(email('resend'))),
  ...operations('microsoft', ['list_messages', 'search_messages'], 'Outlook', collection('value', email('microsoft'))),
  ...operations('microsoft', ['get_message'], 'Outlook', single(email('microsoft'))),
  ...operations('googlecalendar', ['list_events', 'search_events'], '일정',
    (value, envelope) => list(envelope?.items ?? envelope?.events ?? value, event)),
  ...operations('googlecalendar', ['get_event'], '일정 상세', single(event)),
  ...operations('google', ['search', 'custom_search'], '검색', collection('items', searchHit)),
]
