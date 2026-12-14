import { asRecord, asString } from '../../lib/json-coerce'
import { portraitSource, resultImage } from './connector-media'
import {
  collection, date, hasError, list, markdownBody, meta, nonnegativeInt, operations, serviceLink, single,
  type ConnectorItem, type ConnectorPerson, type ProjectField, type Registration, type Row,
} from './connector-model'

function nameOf(raw: unknown) {
  const row = asRecord(raw)
  const name = asString(row?.name)
  return hasError(row) || name === '[REDACTED]' ? undefined : name
}

function entries(raw: unknown) {
  return Array.isArray(raw) ? raw.flatMap(value => {
    const entry = asRecord(value)
    return entry && !hasError(entry) ? [entry] : []
  }) : []
}

function field(name: string, value: unknown): ProjectField[] {
  const text = typeof value === 'number' && Number.isFinite(value) && Math.abs(value) <= Number.MAX_SAFE_INTEGER
    ? String(value) : asString(value)
  return text && text !== '[REDACTED]' ? [{ name, values: [{ text }] }] : []
}

function projects(row: Row) {
  const listed = entries(row.projects)
  const members = entries(row.memberships)
  const names = new Map<string, string | null>()
  for (const project of [...listed, ...members.map(member => asRecord(member.project))]) {
    const id = asString(project?.gid)
    const name = nameOf(project)
    if (!id || id === '[REDACTED]' || !name) continue
    names.set(id, names.has(id) && names.get(id) !== name ? null : name)
  }
  const paths = new Set<string>()
  const included = new Set<string>()
  for (const member of members) {
    const project = asRecord(member.project)
    const id = asString(project?.gid)
    const name = nameOf(project) ?? (id && project?.name == null && !hasError(project) ? names.get(id) : undefined)
    const section = nameOf(member.section)
    if (!name) continue
    if (id && names.get(id) === name) included.add(id)
    paths.add(section ? name + ' / ' + section : name)
  }
  for (const project of listed) {
    const name = nameOf(project)
    if (name && !included.has(asString(project.gid) ?? '')) paths.add(name)
  }
  return [...paths].join(', ')
}

function taskDate(dateOnly: unknown, stamp: unknown) {
  const value = asString(stamp)
  return value && date(value) ? value : date(dateOnly)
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
  const tags = entries(row.tags).flatMap(tag => nameOf(tag) ?? [])
  const properties = entries(row.custom_fields).flatMap(option => {
    const label = nameOf(option)
    return label ? field(label, asString(option.display_value) ?? option.number_value ?? option.text_value) : []
  })
  const notes = asString(row.notes)
  const rich = markdownBody(row.html_notes)
  const type = row.resource_subtype
  return {
    kind: 'task', title, href: serviceLink(row.permalink_url, 'app.asana.com'),
    people: assignee ? [{ field: 'assignee', name: assignee, avatar }] : [],
    metadata: meta({
      status: typeof row.completed === 'boolean' ? row.completed ? '완료' : '미완료' : undefined,
      type: type === 'milestone' ? '마일스톤' : type === 'approval' ? '승인 요청' : undefined,
      assignee, project: projects(row), parent: nameOf(row.parent),
      approval: type === 'approval' ? row.approval_status : undefined,
      start: taskDate(row.start_on, row.start_at), due: taskDate(row.due_on, row.due_at), updated: date(row.modified_at),
      labels: tags.join(', '), subtasks: nonnegativeInt(row.num_subtasks),
    }),
    tags, properties, excerpt: notes, bodyText: rich,
    bodyFormat: rich ? 'html' : undefined,
  }
}

function richText(parts: unknown) {
  if (typeof parts === 'string') return asString(parts)
  return asString(entries(parts).map(part =>
    asString(part.plain_text, '') || asString(asRecord(part.text)?.content, '')).join(''))
}

// Properties are named by the database owner. Decode by type, without
// guessing that a date means due or a people field means assignee.
function property(name: string, prop: Row): ProjectField[] {
  switch (prop.type) {
    case 'select':
    case 'multi_select':
    case 'status':
    case 'people': {
      const raw = prop[prop.type]
      const values = entries(Array.isArray(raw) ? raw : [raw]).flatMap(option => {
        const text = nameOf(option)
        return text ? [{ text, color: asString(option.color) }] : []
      })
      return values.length ? [{ name, values }] : []
    }
    case 'number': return field(name, prop.number)
    case 'rich_text': return field(name, richText(prop.rich_text))
    case 'checkbox': return typeof prop.checkbox === 'boolean' ? [{
      name, values: [{ text: prop.checkbox ? '선택' : '선택 안 함' }], checked: prop.checkbox,
    }] : []
    case 'date': {
      const range = asRecord(prop.date)
      const start = asString(range?.start)
      const end = asString(range?.end)
      return start && !hasError(range) ? field(name, end ? start + ' – ' + end : start) : []
    }
    default: return []
  }
}

function notionPage(row: Row): ConnectorItem | null {
  const values = Object.entries(asRecord(row.properties) ?? {}).flatMap(([name, raw]) => {
    const prop = asRecord(raw)
    return prop && !hasError(prop) ? [{ name, prop }] : []
  })
  const markdown = markdownBody(row.markdown)
  const isMarkdown = row.object === 'page_markdown'
  if (isMarkdown && !markdown) return null
  const title = richText(row.title ?? values.find(({ prop }) => prop.type === 'title')?.prop.title)
    ?? (isMarkdown ? 'Notion 문서' : undefined)
  const statuses = values.filter(({ prop }) => prop.type === 'status')
  const singleStatus = statuses.length === 1 ? statuses[0] : undefined
  const value = nameOf(singleStatus?.prop.status)
  const status = singleStatus && value ? singleStatus.name + ' · ' + value : undefined
  const properties = values.flatMap(({ name, prop }) =>
    prop.type === 'status' && status ? [] : property(name, prop))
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
    kind: 'page', title, href, people, properties,
    missingBlocks: row.truncated === true || (Array.isArray(row.unknown_block_ids) && row.unknown_block_ids.length > 0),
    titleEmoji: asRecord(row.icon)?.type === 'emoji' ? asString(asRecord(row.icon)?.emoji) : undefined,
    metadata: meta({
      status, type: isMarkdown || row.object === 'page' ? undefined : row.object ?? row.type, updated: date(row.last_edited_time ?? row.timestamp),
      author: people.find(p => p.field === 'author')?.name, editor: people.find(p => p.field === 'editor')?.name,
    }),
    excerpt: asString(row.highlight), bodyText: markdown ?? markdownBody(row.text),
    bodyFormat: 'markdown', textLabel: markdown || asString(row.text) ? '문서 내용' : '검색 발췌',
  }
}

export const projectTemplates: Registration[] = [
  ...operations('asana', ['get_tasks', 'get_my_tasks', 'search_tasks', 'list_tasks', 'asana_search_tasks'], '작업',
    (value, envelope) => list(envelope?.data ?? envelope?.tasks ?? value, task)),
  ...operations('asana', ['get_task', 'asana_get_task'], '작업 상세', (value, envelope) => list([envelope?.data ?? value], task)),
  ...operations('notion', ['notion-search', 'search', 'API-post-search'], '검색', collection('results', notionPage)),
  ...operations('notion', ['notion-fetch', 'get_page', 'API-retrieve-a-page', 'retrieve_page_markdown'], '페이지', single(notionPage)),
]
