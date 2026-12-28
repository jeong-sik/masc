import { isSecretJsonKey, isSecretJsonValue } from '../../components/primitives/structured-payload'
import { asRecord, asString } from '../../lib/json-coerce'
import { readInstantMs } from '../../lib/format-time'
import { parseUniqueJson } from '../../lib/json-unique'
import {
  collection,
  date,
  hasError,
  list,
  markdownBody,
  meta,
  nonnegativeInt,
  operations,
  secretDescriptor,
  serviceLink,
  single,
  type ConnectorItem,
  type ConnectorPerson,
  type ConnectorResult,
  type Registration,
  type Row,
  type Template,
} from './connector-model'
import { portraitSource, resultImage } from './connector-media'
import { projectionAudience } from './connector-mcp'
import { isCount } from '../../lib/type-guards'

export function datadogTruncated(source: string | Row): boolean {
  if (typeof source !== 'string') return source.is_truncated === true || asRecord(source.metadata)?.is_truncated === true
  if (source.trimStart().startsWith('{')) {
    try {
      const metadata = asRecord(parseUniqueJson(source))
      return !!metadata && projectionAudience(metadata) === 'show' && datadogTruncated(metadata)
    } catch { return false }
  }
  // Metadata may precede a Keeper projection or be its own public SDK text
  // block. Do not search the escaped text of private blocks inside JSON.
  const block = /^\s*<metadata>([\s\S]*?)<\/metadata>/i.exec(source)?.[1]
  return block !== undefined
    ? /<is_truncated>\s*true\s*<\/is_truncated>/i.test(block)
    : /^\s*<is_truncated>\s*true\s*<\/is_truncated>\s*$/im.test(source)
}

function instant(value: unknown) {
  const text = asString(value)
  return readInstantMs(text) !== null ? text : undefined
}

function publicDetail(value: unknown) {
  const row = asRecord(value)
  return row && !hasError(row) && projectionAudience(row) === 'show' ? row : null
}

// These two complete Datadog exports have no JSON value. Only accept
// the named tool's entire envelope. Preserve the column types as text and
// let the existing sheet reader choose whether a numeric axis is possible.
export function datadogExport(name: string, operation: string, source: string): ConnectorResult | null {
  const text = source.trim().replaceAll('\r\n', '\n')
  if (name === 'datadog_search_datadog_events' &&
    /^<METADATA>\s*<count>0<\/count>\s*<\/METADATA>\s*<JSON_DATA>\s*<\/JSON_DATA>$/.test(text)) {
    return { service: 'datadog', operation, kind: 'list', items: [], emptyLabel: '조회된 이벤트가 없습니다.' }
  }
  if (name !== 'datadog_aggregate_events') return null
  const match = /^<METADATA>\s*<total_buckets>(\d+)<\/total_buckets>\s*<\/METADATA>\s*<TSV_DATA>\n([^<>]+)\n<\/TSV_DATA>$/.exec(text)
  if (!match) return null
  const [header, ...entries] = match[2]!.split('\n')
  const columns = header!.split('\t')
  if (entries.length !== Number(match[1]) || !entries.length || columns.length < 2
    || columns.some(c => !c.trim() || isSecretJsonKey(c) || isSecretJsonValue(c))) return null
  const rows = entries.map(line => line.split('\t').map(cell => isSecretJsonValue(cell) ? '[REDACTED]' : cell))
  if (rows.some(row => row.length !== columns.length || row.some((value, i) => secretDescriptor(columns[i]!, value)))) return null
  return { service: 'datadog', operation, kind: 'sheet', range: '이벤트 집계', columns, rows }
}

function words(value: unknown) {
  return Array.isArray(value) ? value.flatMap(tag => {
    const text = asString(tag)
    return text && text !== '[REDACTED]' ? [text] : []
  }) : []
}

function monitor(row: Row): ConnectorItem | null {
  if (projectionAudience(row) !== 'show') return null
  const title = asString(row.name)
  const status = asString(row.status) ?? asString(row.overall_state)
  if (!title || !status || (!isCount(row.id) && !asString(row.id))) return null
  const name = asString(row.creator) ?? asString(publicDetail(row.creator)?.name)
  const tags = words(row.tags)
  const updated = row.modified ?? row.created_at
  return {
    kind: 'alert', title, href: serviceLink(row.url, 'app.datadoghq.com', 'app.datadoghq.eu', '.datadoghq.com'),
    tags, metadata: meta({ status, owner: name, type: row.type, updated: date(updated) && updated,
      labels: tags.join(', '), code: String(row.id) }),
    bodyText: markdownBody(row.message), bodyFormat: 'markdown',
    preview: typeof row.query === 'string' && row.query !== '[REDACTED]' ? { kind: 'code', source: row.query } : undefined,
  }
}

function datadogEvent(row: Row): ConnectorItem | null {
  const attrs = asRecord(row.attributes) ?? row
  if (projectionAudience(row) !== 'show' || projectionAudience(attrs) !== 'show') return null
  const title = asString(attrs.title)
  if (!title || hasError(attrs) || (!asString(row.event_id) && !asString(row.id) && !isCount(row.id))) return null
  const tags = words(attrs.tags)
  const time = asString(attrs.timestamp)
  return {
    kind: 'event', title, tags, href: serviceLink(attrs.url, '.datadoghq.com', '.datadoghq.eu'),
    timestamp: date(time) ? time : undefined,
    metadata: meta({ labels: tags.join(', '), status: attrs.status, type: attrs.alert_type, host: attrs.host }),
    bodyText: markdownBody(attrs.message ?? attrs.text), bodyFormat: 'markdown',
  }
}

function linearIssue(row: Row): ConnectorItem | null {
  if (projectionAudience(row) !== 'show') return null
  const id = asString(row.identifier)
  const title = asString(row.title)
  if (!id || !title) return null
  const assignee = publicDetail(row.assignee)
  const name = asString(assignee?.displayName) ?? asString(assignee?.name) ?? asString(row.assignee)
  const tags = words(row.labels)
  const people: ConnectorPerson[] = name && name !== '[REDACTED]' ? [{
    field: 'assignee', name,
    avatar: portraitSource([assignee?.avatarUrl, assignee?.avatar_url], value => resultImage(value, 'uploads.linear.app')),
  }] : []
  return {
    kind: 'issue', code: id, title: id + ' · ' + title,
    href: serviceLink(row.url, 'linear.app'), tags, people,
    metadata: meta({
      status: publicDetail(row.state)?.name ?? row.status ?? row.state, assignee: people[0]?.name,
      project: publicDetail(row.project)?.name ?? row.project, space: publicDetail(row.team)?.name ?? row.team,
      priority: publicDetail(row.priority)?.name ?? nonnegativeInt(row.priority) ?? row.priority,
      due: date(row.dueDate), updated: date(row.updatedAt), labels: tags.join(', '),
    }),
    bodyText: markdownBody(row.description), bodyFormat: 'markdown',
  }
}

const issues: Template['decode'] = (value, envelope) => {
  const data = asRecord(envelope?.data)
  const result = data?.issues ?? envelope?.issues
  const connection = asRecord(result)
  if ((data && !publicDetail(data)) || (connection && !publicDetail(connection))) return null
  const view = list(connection?.nodes ?? result ?? value, linearIssue)
  return view && (envelope?.hasNextPage === true || asRecord(connection?.pageInfo)?.hasNextPage === true)
    ? { ...view, page: { more: true, incomplete: false } } : view
}

function incident(row: Row): ConnectorItem | null {
  if (projectionAudience(row) !== 'show') return null
  const title = asString(row.title) ?? asString(row.summary)
  const status = asString(row.status)
  if (!title || !status || !asString(row.id)) return null
  const people = Array.isArray(row.assignments) ? row.assignments.flatMap(assignment => {
    const entry = publicDetail(assignment)
    const user = publicDetail(entry?.assignee)
    const name = asString(user?.summary)
    return name && name !== '[REDACTED]'
      ? [{ field: 'assignee' as const, name }] : []
  }) : []
  return {
    kind: 'alert', title, href: serviceLink(row.html_url, '.pagerduty.com'), people,
    metadata: meta({ status, level: row.urgency, priority: publicDetail(row.priority)?.summary,
      service: publicDetail(row.service)?.summary, assignee: people.map(p => p.name).join(', '),
      start: instant(row.created_at), updated: instant(row.last_status_change_at) }),
    excerpt: asString(row.description),
  }
}

function vercel(row: Row): ConnectorItem | null {
  if (projectionAudience(row) !== 'show') return null
  const title = asString(row.name)
  const status = asString(row.readyState) ?? asString(row.state)
  if (!title || !status || !(asString(row.uid) ?? asString(row.id))) return null
  const detail = asRecord(row.meta)
  const creator = asRecord(row.creator)
  if ((detail && !publicDetail(detail)) || (creator && !publicDetail(creator))) return null
  const author = asString(creator?.username) ?? asString(detail?.githubCommitAuthorName)
  return {
    kind: 'deployment', title, href: serviceLink(row.inspectorUrl, 'vercel.com'),
    metadata: meta({ status, environment: row.target, author, branch: detail?.githubCommitRef,
      commit: detail?.githubCommitSha, project: detail?.githubRepo }),
    excerpt: asString(detail?.githubCommitMessage),
  }
}

function ticket(row: Row): ConnectorItem | null {
  if (projectionAudience(row) !== 'show') return null
  const id = nonnegativeInt(row.id)
  const subject = asString(row.subject)
  if (!id || !subject || !asString(row.status)) return null
  const tags = words(row.tags)
  const code = '#' + id
  return {
    kind: 'issue', code, title: code + ' · ' + subject, tags,
    href: serviceLink(row.html_url, '.zendesk.com'),
    metadata: meta({ status: row.status, type: row.type, priority: row.priority,
      updated: date(row.updated_at), labels: tags.join(', ') }),
    excerpt: asString(row.description),
  }
}

export const serviceActivityTemplates: Registration[] = [
  ...operations('datadog', ['search_datadog_events', 'search_events', 'list_events'], '이벤트 조회',
    (value, row) => list(row?.events ?? row?.data ?? value, datadogEvent)),
  ...operations('datadog', ['search_datadog_monitors', 'list_monitors', 'search_monitors'], '모니터 상태', collection('monitors', monitor)),
  ...operations('datadog', ['get_datadog_monitor', 'get_monitor'], '모니터 상세', single(monitor)),
  ...operations('linear', ['list_issues', 'search_issues'], '이슈 목록', issues),
  ...operations('linear', ['get_issue'], '이슈 상세', single(linearIssue)),
  ...operations('pagerduty', ['list_incidents', 'get_incidents'], '장애 목록', collection('incidents', incident)),
  ...operations('pagerduty', ['get_incident'], '장애 상세', (value, row) => list([row?.incident ?? value], incident)),
  ...operations('vercel', ['list_deployments'], '배포 이력', collection('deployments', vercel)),
  ...operations('vercel', ['get_deployment'], '배포 상세', single(vercel)),
  ...operations('zendesk', ['list_tickets', 'search_tickets'], '지원 요청',
    (value, row) => list(row?.tickets ?? row?.results ?? value, ticket)),
  ...operations('zendesk', ['get_ticket'], '지원 요청 상세', (value, row) => list([row?.ticket ?? value], ticket)),
]
