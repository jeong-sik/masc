import { portraitSource, resultImage } from './connector-media'
import { asRecord, asString } from '../../lib/json-coerce'
import {
  hasError,
  list,
  markdownBody,
  meta,
  operations,
  recordedArgs,
  serviceLink,
  single,
  type ConnectorItem,
  type ItemDecoder,
  type Registration,
  type Row,
  type Template,
} from './connector-model'
import { isCount } from '../../lib/type-guards'

// Protobuf JSON can omit an empty repeated field. Accept that only when
// the rest of this response is empty or consists of declared companions.
export function googleRows(row: Row | null, key: string, companions: readonly string[] = []) {
  if (!row) return null
  const items = row[key]
  if (Object.hasOwn(row, key)) return Array.isArray(items) ? items : null
  return Object.keys(row).every(field => ((field === 'nextPageToken' || field === 'next_page_token') && asString(row[field]))
    || companions.includes(field)) ? [] : null
}

export function googleCollection(key: string, read: ItemDecoder): Template['decode'] {
  return (_, row) => list(googleRows(row, key), read, row)
}

export function googleSingle(inputId: string, decode: ItemDecoder, idAlias?: string): Template['decode'] {
  return (value, row, input) => {
    const requested = recordedArgs(input)?.[inputId]
    if (requested != null && (!row || (row.id ?? (idAlias && row[idAlias])) !== requested)) return null
    return single(decode)(value, row)
  }
}

function contact(row: Row): ConnectorItem | null {
  const email = asString(row.emailAddress ?? row.email)
  const name = asString(row.displayName ?? row.name)
  const title = name ?? email
  if (!title || title === '[REDACTED]') return null
  const photos = Array.isArray(row.photos) ? row.photos.flatMap(raw => {
    const photo = asRecord(raw)
    return photo && !hasError(photo) && photo.default !== true ? [photo.url] : []
  }) : []
  const avatar = portraitSource(photos, value => resultImage(value, '.googleusercontent.com'))
  return { kind: 'reference', title, href: null, portrait: avatar,
    metadata: meta({ email: name && email, type: row.userType }) }
}

function chatAttachments(row: Row) {
  const files = []
  const attachments = row.attachments ?? []
  if (!Array.isArray(attachments)) return null
  for (const raw of attachments) {
    const part = asRecord(raw)
    if (!part || hasError(part)) return null
    files.push({ name: asString(part.filename) ?? asString(part.mimeType) ?? '첨부 파일' })
  }
  return files
}

function message(row: Row): ConnectorItem | null {
  if (!asString(row.messageId)) return null
  const sender = asRecord(row.sender)
  const author = asString(sender?.displayName) ?? asString(sender?.email)
  if (hasError(sender)) return null
  const body = markdownBody(row.plaintextBody)
  const files = chatAttachments(row)
  const quote = asRecord(row.quotedMessageMetadata)
  const quoted = asString(quote?.plaintextBody)
  const forwarded = quote?.quoteType === 'FORWARD'
  const source = forwarded ? asRecord(quote.forwardedMetadata) : null
  const quotedFiles = forwarded ? chatAttachments(quote) : []
  if (!files || !quotedFiles || hasError(quote) || hasError(source)
    || (!body && !files.length && !quoted && !quotedFiles.length)) return null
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
    quote: quoted || quotedFiles.length ? {
      author: asString(quote?.sender), text: quoted, files: quotedFiles,
      source: forwarded ? asString(source?.conversationDisplayName) ?? '전달된 메시지' : undefined,
    } : undefined,
    bodyFormat: 'markdown', bodyText: body,
  }
}

const memberships: Template['decode'] = (_, row) => {
  const users = list(googleRows(row, 'memberships', ['groupMemberships']), record => {
    const group = asString(record.groupId)
    if (group && !record.member) return { kind: 'reference' as const, title: group, href: null,
      metadata: meta({ type: '그룹', access: record.role, status: record.state }) }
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

const contacts: Template['decode'] = (_, row) => {
  if (row && Object.hasOwn(row, 'contacts')) {
    return Object.hasOwn(row, 'results') ? null : list(row.contacts, contact)
  }
  return list(googleRows(row, 'results'), contact)
}

function googleTask(row: Row): ConnectorItem | null {
  const id = asString(row.id)
  if (!id || (row.title !== undefined && typeof row.title !== 'string')) return null
  // An individual task can be untitled. Its ID still distinguishes it from other tasks.
  const title = asString(row.title) ?? id
  const status = row.deleted === true ? '삭제됨'
    : row.completed === true ? '완료' : row.completed === false ? '미완료' : undefined
  return {
    kind: 'task', title, href: serviceLink(row.link, 'tasks.google.com', 'calendar.google.com'),
    metadata: meta({ status, due: row.deadlineDate, updated: row.lastModified, project: row.taskListId }),
    excerpt: asString(row.description),
  }
}

const taskById = googleSingle('taskId', googleTask)
const taskUpdate: Template['decode'] = (value, row, input) => {
  const args = recordedArgs(input)
  // Updating a series returns its current occurrence, which can have a new ID.
  if (args?.updateSeries === true) return single(googleTask)(value, row)
  return taskById(value, row, args)
}

const taskLists: Template['decode'] = (_, row) => {
  if (row && Object.hasOwn(row, 'hasMoreItems') && typeof row.hasMoreItems !== 'boolean') return null
  return list(googleRows(row, 'taskLists', ['hasMoreItems']), entry => {
    const title = asString(entry.title)
    return title && asString(entry.id)
      ? { kind: 'folder', title, href: null, metadata: meta({ updated: entry.lastModified }) }
      : null
  })
}

export const googleWorkspaceTemplates: Registration[] = [
  ...operations('googletasks', ['list_task_lists'], '작업 목록', taskLists),
  ...operations('googletasks', ['list_tasks'], '할 일', googleCollection('tasks', googleTask)),
  ...operations('googletasks', ['get_task'], '할 일 상세', taskById),
  ...operations('googletasks', ['create_task'], '할 일 만들기', single(googleTask)),
  ...operations('googletasks', ['update_task'], '할 일 수정', taskUpdate),
  ...operations('googletasks', ['complete_task'], '할 일 완료', taskById),
  ...operations('googletasks', ['uncomplete_task'], '할 일 다시 열기', taskById),
  ...operations('googletasks', ['delete_task'], '할 일 삭제', taskById),
  ...operations('googletasks', ['undelete_task'], '할 일 복구', taskById),
  ...operations('googlechat', ['list_messages'], '대화', googleCollection('messages', message)),
  ...operations('googlechat', ['search_messages'], '메시지 검색', googleCollection('messages', message)),
  ...operations('googlechat', ['list_memberships'], '참여자', memberships),
  ...operations('googlechat', ['search_conversations'], '대화 검색', googleCollection('conversations', conversation)),
  ...operations('googlechat', ['get_notification_settings'], '알림 설정', single(notifications)),
  ...operations('googlecontacts', ['get_user_profile'], '프로필', single(contact)),
  ...operations('googlecontacts', ['search_contacts'], '연락처', contacts),
  ...operations('googlecontacts', ['search_directory_people'], '조직 검색', googleCollection('results', contact)),
]
