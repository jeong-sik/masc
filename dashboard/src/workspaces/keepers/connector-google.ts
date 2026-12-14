import { asRecord, asString } from '../../lib/json-coerce'
import { hasError, isCount, list, markdownBody, meta, operations, single, type ConnectorItem, type ItemDecoder,
  type Registration, type Row, type Template } from './connector-model'

// Protobuf JSON can omit an empty repeated field. Accept that only when
// the rest of this response is empty or consists of declared companions.
export function googleRows(row: Row | null, key: string, companions: readonly string[] = []) {
  if (!row) return null
  const items = row[key]
  if (Object.hasOwn(row, key)) return Array.isArray(items) ? items : null
  return Object.keys(row).every(field => (field === 'nextPageToken' && asString(row[field]))
    || companions.includes(field)) ? [] : null
}

export function googleCollection(key: string, read: ItemDecoder): Template['decode'] {
  return (_, row) => list(googleRows(row, key), read, row)
}

function contact(row: Row): ConnectorItem | null {
  const email = asString(row.emailAddress ?? row.email)
  const name = asString(row.displayName ?? row.name)
  const title = name ?? email
  return title && title !== '[REDACTED]' ? {
    kind: 'reference', title, href: null, metadata: meta({ email: name && email, type: row.userType }),
  } : null
}

function message(row: Row): ConnectorItem | null {
  if (!asString(row.messageId)) return null
  const sender = asRecord(row.sender)
  const author = asString(sender?.displayName) ?? asString(sender?.email)
  if (hasError(sender)) return null
  const body = markdownBody(row.plaintextBody)
  const files = []
  const attachments = row.attachments ?? []
  if (!Array.isArray(attachments)) return null
  for (const raw of attachments) {
    const part = asRecord(raw)
    if (!part || hasError(part)) return null
    files.push({ name: asString(part.filename) ?? asString(part.mimeType) ?? '첨부 파일' })
  }
  const quote = asRecord(row.quotedMessageMetadata)
  const quoted = asString(quote?.plaintextBody)
  if (hasError(quote) || (!body && !files.length && !quoted)) return null
  const reactions = Array.isArray(row.reactionSummaries) ? row.reactionSummaries.flatMap(raw => {
    const reaction = asRecord(raw)
    const name = asString(reaction?.emoji)
    return name && isCount(reaction?.count) && !hasError(reaction) ? [{ name, count: reaction.count }] : []
  }) : []
  const timestamp = asString(row.createTime)
  return {
    kind: 'message', title: author ?? '보낸 사람 미제공', href: null,
    people: author ? [{ field: 'sender', name: author }] : [],
    metadata: meta({ type: row.threadedReply === true ? '스레드 답글' : undefined }),
    files, reactions, timestamp: timestamp && Number.isFinite(Date.parse(timestamp)) ? timestamp : undefined,
    quote: quoted ? { author: asString(asRecord(quote?.sender)?.displayName), text: quoted } : undefined,
    bodyFormat: 'markdown', bodyText: body,
  }
}

const memberships: Template['decode'] = (_, row) => {
  const users = list(googleRows(row, 'memberships', ['groupMemberships']), record => {
    const member = asRecord(record.member)
    const item = member && !hasError(member) && contact(member)
    return item ? { ...item, metadata: { ...item.metadata, ...meta({ access: record.role, status: record.state }) } } : null
  })
  const groups = list(googleRows(row, 'groupMemberships', ['memberships']), record => {
    const title = asString(record.groupId)
    return title ? { kind: 'reference', title, href: null, metadata: meta({ type: '그룹', status: record.state }) } : null
  })
  return users && groups ? { kind: 'list', items: [...users.items, ...groups.items] } : null
}

function conversation(row: Row): ConnectorItem | null {
  const id = asString(row.conversationId)
  return id ? { kind: 'reference', title: asString(row.displayName) ?? id, href: null,
    metadata: meta({ type: row.conversationType, updated: row.lastActiveTimestamp }) } : null
}

function notifications(row: Row): ConnectorItem | null {
  const tags = [row.notificationSetting, row.muteSetting, row.followState].flatMap(raw => asString(raw) ?? [])
  return tags.length ? { kind: 'reference', title: row.threadId ? '스레드 알림' : '대화 알림',
    href: null, metadata: meta({ status: tags.join(' · ') }) } : null
}

export const googlePeopleTemplates: Registration[] = [
  ...operations('googlechat', ['list_messages'], '대화', googleCollection('messages', message)),
  ...operations('googlechat', ['search_messages'], '메시지 검색', googleCollection('messages', message)),
  ...operations('googlechat', ['list_memberships'], '참여자', memberships),
  ...operations('googlechat', ['search_conversations'], '대화 검색', googleCollection('conversations', conversation)),
  ...operations('googlechat', ['get_notification_settings'], '알림 설정', single(notifications)),
  ...operations('googlecontacts', ['get_user_profile'], '프로필', single(contact)),
  ...operations('googlecontacts', ['search_contacts'], '연락처', googleCollection('results', contact)),
  ...operations('googlecontacts', ['search_directory_people'], '조직 검색', googleCollection('results', contact)),
]
