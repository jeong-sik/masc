import { googleWorkspaceTemplates } from './connector-google'
import { slackText } from './connector-slack-text'
import { projectTemplates } from './connector-projects'
import { mailTemplates } from './connector-mail'
import { calendarTemplates } from './connector-calendar'
import { asRecord, asString } from '../../lib/json-coerce'
import { portraitSource, resultImage } from './connector-media'
import {
  collection, date, hasError, list, meta, nonnegativeInt, operations, serviceLink,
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
  // A generic profile may belong to another participant, including when
  // the actual sender is a bot. Only use it with a positive user ID match.
  const generic = asRecord(row.profile)
  const matched = userId && userId !== '[REDACTED]' && (generic?.id === userId || generic?.user_id === userId)
  const candidate = asRecord(row.user_profile) ?? asRecord(user?.profile) ?? (matched ? generic : null)
  const profile = !hasError(user) && !hasError(candidate) && compatible(userId, candidate?.id)
    && compatible(userId, candidate?.user_id) ? candidate : null
  const botProfile = asRecord(row.bot_profile)
  const bot = !profile && !hasError(botProfile) && compatible(userId, botProfile?.user_id)
    && compatible(row.bot_id, botProfile?.id) ? botProfile : null
  const name = asString(profile?.display_name) ?? asString(profile?.real_name)
    ?? asString(bot?.name) ?? asString(user?.name) ?? asString(row.username) ?? asString(row.user)
  if (!name || name === '[REDACTED]') return
  const photos = profile ?? asRecord(bot?.icons)
  const avatar = photos && !hasError(photos) ? portraitSource([
    photos?.image_72, photos?.image_48, photos?.image_64, photos?.image_36, photos?.image_32,
    photos?.image_24, photos?.image_192, photos?.image_512, photos?.image_1024, photos?.image_original,
  ], value => resultImage(value, 'avatars.slack-edge.com', 'a.slack-edge.com')) : undefined
  return { field: 'sender', name, avatar }
}

export function slackMessage(row: Row, envelope: Row | null, transcript = false): ConnectorItem | null {
  const { excerpt, message } = slackText(row, transcript)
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
  if ((!excerpt && !files.length) || !(sender || channel || asString(row.ts))) return null
  const timestamp = sentAt(row.ts)
  return {
    kind: 'message', title: sender?.name ?? '메시지', href: serviceLink(row.permalink, '.slack.com'),
    people: sender ? [sender] : [], files, reactions,
    metadata: meta({
      channel: channel && '#' + channel.replace(/^#/, ''), updated: timestamp ? undefined : date(row.timestamp),
      replies: nonnegativeInt(row.reply_count), attachments: files.length ? String(files.length) : undefined,
    }),
    excerpt, message, timestamp,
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
    }, null, true)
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
  return list(Array.isArray(value) ? value : messages?.matches ?? envelope?.messages ?? envelope?.matches,
    (row, context) => slackMessage(row, context), envelope)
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
  ...operations('slack', ['search_messages', 'slack_search_public', 'slack_search_public_and_private'], '메시지 검색', slackMessages),
  ...operations('slack', ['slack_read_channel', 'conversations_history'], '채널 대화', slackMessages),
  ...operations('slack', ['slack_read_thread', 'conversations_replies'], '스레드', slackMessages),
  ...projectTemplates,
  ...mailTemplates,
  ...calendarTemplates,
  ...googleWorkspaceTemplates,
  ...operations('google', ['search', 'custom_search'], '검색', collection('items', searchHit)),
]
