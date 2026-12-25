import { resultImage } from './connector-media'
import { actionTemplates } from './connector-actions'
import { asRecord, asString } from '../../lib/json-coerce'
import {
  assigneeIdentity,
  collection,
  date,
  hasError,
  list,
  meta,
  operations,
  serviceLink,
  single,
  type ConnectorItem,
  type Registration,
  type Row,
  type Template,
} from './connector-model'
import { isCount } from '../../lib/type-guards'

function count(raw: unknown): string | undefined {
  if (isCount(raw)) return String(raw)
  return typeof raw === 'string' && /^\d+$/.test(raw) ? raw : undefined
}

function deployment(raw: Row): ConnectorItem | null {
  const row = asRecord(raw.node) ?? raw
  const id = asString(row.id)
  const status = asString(row.status)
  if (!id || !status || hasError(row)) return null
  const details = asRecord(row.meta)
  const detail = hasError(details) ? null : details
  const service = asRecord(row.service)?.name ?? row.serviceName
  return {
    kind: 'deployment', title: asString(service) ?? id, href: serviceLink(row.url, 'railway.app', 'railway.com'),
    metadata: meta({
      status, environment: asRecord(row.environment)?.name ?? row.environmentName,
      project: detail?.repo, branch: detail?.branch, commit: detail?.commitHash, author: detail?.commitAuthor,
      start: date(row.createdAt) && row.createdAt, updated: date(row.updatedAt) && row.updatedAt,
    }),
    excerpt: asString(detail?.commitMessage) ?? (service ? id : undefined),
  }
}

const railway: Template['decode'] = (value, envelope) => {
  const data = asRecord(envelope?.data)
  const deployments = data?.deployments ?? envelope?.deployments
  const connection = asRecord(deployments)
  if (hasError(data) || hasError(connection)) return null
  const result = list(connection?.edges ?? deployments ?? value, deployment)
  return result && asRecord(connection?.pageInfo)?.hasNextPage === true
    ? { ...result, page: { more: true, incomplete: false } } : result
}

function pod(row: Row): ConnectorItem | null {
  const id = asString(row.id)
  const status = asString(row.desiredStatus)
  if (!id || !status) return null
  const gpu = asRecord(asRecord(row.machine)?.gpuType)
  const price = typeof row.costPerHr === 'number' && Number.isFinite(row.costPerHr) ? row.costPerHr : undefined
  return {
    kind: 'instance', title: asString(row.name) ?? id, href: serviceLink(row.url, 'console.runpod.io'),
    metadata: meta({
      status: `목표 ${status}`, region: row.dataCenterId ?? asRecord(row.machine)?.dataCenterId,
      instance: gpu?.displayName ?? asRecord(row.machine)?.gpuDisplayName ?? row.gpuTypeId,
      rate: price === undefined ? undefined : `$${price}/h`,
    }), excerpt: asString(row.imageName),
  }
}

function worker(row: Row): ConnectorItem | null {
  const title = asString(row.name) ?? asString(row.id)
  if (!title) return null
  return {
    kind: 'deployment', title, href: serviceLink(row.url, 'dash.cloudflare.com'),
    metadata: meta({
      updated: date(row.modified_on ?? row.created_on), type: row.usage_model, status: row.status,
    }),
    excerpt: asString(row.description),
  }
}

function instance(row: Row): ConnectorItem | null {
  const id = asString(row.InstanceId)
  if (!id) return null
  const name = Array.isArray(row.Tags) ? row.Tags.map(asRecord).find(t => t?.Key === 'Name')?.Value : null
  return {
    kind: 'instance', title: asString(name) ?? id, href: null,
    metadata: meta({
      status: asRecord(row.State)?.Name, instance: row.InstanceType, region: asRecord(row.Placement)?.AvailabilityZone,
      updated: date(row.LaunchTime),
    }), excerpt: name ? id : undefined,
  }
}

const ec2: Template['decode'] = (_, envelope) => {
  if (!Array.isArray(envelope?.Reservations)) return null
  const items: ConnectorItem[] = []
  for (const raw of envelope.Reservations) {
    const reservation = asRecord(raw)
    if (!reservation || hasError(reservation)) return null
    const instances = list(reservation.Instances, instance)
    if (!instances) return null
    for (const item of instances.items) items.push(item)
  }
  return { kind: 'list', items }
}

function bucket(row: Row): ConnectorItem | null {
  const title = asString(row.Name)
  return title ? {
    kind: 'folder', title, href: null,
    metadata: meta({ region: row.BucketRegion, updated: date(row.CreationDate) }),
  } : null
}

function table(row: Row): ConnectorItem | null {
  const title = asString(row.name)
  if (!title) return null
  return {
    kind: 'database', title, href: null,
    metadata: meta({
      space: row.schema, count: count(row.rows),
      status: typeof row.rls_enabled === 'boolean' ? row.rls_enabled ? 'RLS 켜짐' : 'RLS 꺼짐' : undefined,
    }), excerpt: asString(row.comment),
  }
}

// Equal-width bars are meaningful only when the returned buckets have a
// constant interval. Never fill gaps or turn an unavailable count into zero.
function occurrences(raw: unknown): ConnectorItem['preview'] {
  const stats = asRecord(raw)
  const period = Array.isArray(stats?.['24h']) ? '24h' : '14d'
  const points = stats?.[period]
  if (!Array.isArray(points) || points.length < 2) return
  const buckets: [string, number][] = []
  let last: number | undefined
  let interval: number | undefined
  for (const tuple of points) {
    if (!Array.isArray(tuple) || tuple.length !== 2) return
    const [seconds, value] = tuple
    if (!Number.isSafeInteger(seconds) || !Number.isSafeInteger(value) || value < 0) return
    const time = new Date(seconds * 1000)
    if (!Number.isFinite(time.getTime())) return
    if (last !== undefined) {
      interval ??= seconds - last
      if (interval <= 0 || seconds - last !== interval) return
    }
    buckets.push([time.toISOString(), value])
    last = seconds
  }
  return { kind: 'occurrences', period, buckets }
}

// Keep Sentry's opaque IDs local to this response. Qualify a display name
// only when it would otherwise merge distinct assignees in the chart.
function issues(rows: unknown) {
  if (!Array.isArray(rows)) return null
  const roles = new Map<string, Set<string>>()
  const peers = new Map<string, Map<string | undefined, string>>()
  const owners = rows.map(raw => {
    const owner = asRecord(asRecord(raw)?.assignedTo)
    const name = asString(owner?.name)
    if (!owner || hasError(owner) || !name || name === '[REDACTED]') return
    const role = owner.type === 'team' ? '팀' : owner.type === 'user' ? '개인' : '유형 미상'
    const label = name + ' · ' + role
    const kinds = roles.get(name) ?? new Set<string>()
    roles.set(name, kinds.add(role))
    const ids = peers.get(label) ?? new Map<string | undefined, string>()
    const rawId = asString(owner.id) ?? count(owner.id)
    const id = rawId === '[REDACTED]' ? undefined : rawId
    ids.set(id, label)
    peers.set(label, ids)
    const identity = JSON.stringify([role, id, id === undefined ? name : undefined])
    return { name, kinds, ids, id, identity }
  })
  // Reserve real names before adding labels. Ordinals can change as new
  // assignees arrive, so they are presentation only.
  const used = new Set(roles.keys())
  for (const [label, ids] of peers) {
    const ordered = [...ids.keys()].sort()
    ordered.forEach((id, index) => {
      const base = ids.size === 1 ? label : label + ' ' + (id ? index + 1 : '(식별 정보 없음)')
      let text = base
      for (let n = 2; used.has(text); n++) text = base + ' (' + n + ')'
      used.add(text)
      ids.set(id, text)
    })
  }
  return list(rows, (row, _, index) => {
    const owner = owners[index]
    if (!owner) return alert(row)
    const { name, kinds, ids, id } = owner
    return alert(row, ids.size > 1 || kinds.size > 1 ? ids.get(id) : name, owner.identity)
  })
}

function alert(row: Row, assignee?: string, identity?: string): ConnectorItem | null {
  const title = asString(row.title)
  const key = asString(row.shortId) ?? asString(row.id)
  if (!title || !key) return null
  const owner = asRecord(row.assignedTo)
  const avatar = assignee && owner?.type === 'user' ? resultImage(owner.avatarUrl, 'sentry.io', '.sentry.io') : undefined
  const details = asRecord(row.metadata)
  const detail = hasError(details) ? null : details
  const path = asString(detail?.filename)
  const culprit = asString(row.culprit)
  return {
    [assigneeIdentity]: identity,
    people: assignee ? [{ field: 'assignee', name: assignee, avatar }] : [],
    kind: 'alert', title: `${key} · ${title}`, href: serviceLink(row.permalink, 'sentry.io', '.sentry.io'),
    metadata: meta({
      status: row.status, level: row.level, project: asRecord(row.project)?.name,
      assignee, priority: row.priority, comments: count(row.numComments), path: path !== culprit ? path : undefined,
      count: count(row.count), users: count(row.userCount), firstSeen: date(row.firstSeen), lastSeen: date(row.lastSeen),
    }), excerpt: culprit ?? asString(detail?.function), preview: occurrences(row.stats),
  }
}

function log(row: Row, envelope: Row | null): ConnectorItem | null {
  // In v1, content.attributes holds custom fields, not the log body.
  const content = envelope?.data == null && Array.isArray(envelope?.logs) && row.message == null
    ? asRecord(row.content) : null
  const attrs = asRecord(row.attributes) ?? content ?? row
  const message = asString(attrs.message)
  if (!message || hasError(attrs)) return null
  const service = asString(attrs.service) ?? asString(attrs.host)
  // Datadog tags may include arbitrary application payloads. Surface
  // only named operational facets and leave private fields in the source.
  const tags = Array.isArray(attrs.tags) ? attrs.tags.flatMap(value => asString(value) ?? []) : []
  const tag = (key: string) => {
    const prefix = key + ':'
    const values = tags.filter(value => value.startsWith(prefix))
      .map(value => value.slice(prefix.length)).filter(Boolean)
    return [...new Set(values)].join(', ')
  }
  const extra = asRecord(attrs.attributes)
  const env = tag('env') || asString(extra?.env)
  const version = tag('version') || asString(extra?.version)
  return {
    kind: 'log', title: service ?? '로그', href: null, metadata: meta({
      level: attrs.status, service, host: attrs.host, updated: attrs.timestamp,
      environment: env, version, region: tag('region'), source: tag('source'),
    }), excerpt: message,
  }
}

const logColumns = new Set(['timestamp', 'level', 'message'])

// A RailQL log query answers rows under named columns. Only a log's columns
// are read; a metric series, other columns, a cell that is neither text nor
// null, or a row that does not fit its columns stay in the raw result. The
// query's warnings and whether more rows exist are said with the rows.
const railwayLogs: Template['decode'] = value => {
  const answer = asRecord(value)
  const table = asRecord(answer?.rows)
  const warnings = answer?.warnings
  if (answer?.resultType !== 'rows' || !table || !Array.isArray(table.columns) || !Array.isArray(table.rows)
    || !Array.isArray(warnings) || !warnings.every(warning => typeof warning === 'string')) return null
  const names = table.columns.map(column => asString(asRecord(column)?.name))
  if (!names.includes('message') || new Set(names).size !== names.length
    || names.some(name => name === undefined || !logColumns.has(name))) return null
  const more = asRecord(table.hasMore)
  if (!more || typeof more.older !== 'boolean' || typeof more.newer !== 'boolean') return null
  const environment = asString(asRecord(answer.environment)?.name)
  const items: ConnectorItem[] = []
  for (const row of table.rows) {
    if (!Array.isArray(row) || row.length !== names.length
      || !row.every(cell => cell === null || typeof cell === 'string')) return null
    const cell = (name: string) => names.includes(name) ? row[names.indexOf(name)] as string | null : null
    const message = cell('message')
    if (message === null) return null
    items.push({ kind: 'log', title: environment ?? '로그', href: null, excerpt: message,
      metadata: meta({ updated: cell('timestamp'), level: cell('level'), environment }) })
  }
  return { kind: 'list', items, note: warnings.length ? warnings.join(' · ') : undefined,
    page: { more: more.older || more.newer, incomplete: false } }
}

export const operationsTemplates: Registration[] = [
  ...operations('railway', ['list-deployments', 'list_deployments', 'deployment_list'], '배포', railway),
  ...operations('railway', ['railql-query'], '로그 조회', railwayLogs),
  ...actionTemplates,
  ...operations('runpod', ['list_pods', 'get_pods'], 'Pods', collection('pods', pod)),
  ...operations('runpod', ['get_pod'], 'Pod', single(pod)),
  ...operations('cloudflare', ['workers_list', 'workers_list_scripts', 'list_workers'], 'Workers',
    (value, env) => list(env?.result ?? env?.workers ?? value, worker)),
  ...operations('aws', ['describe_instances', 'ec2_describe_instances'], 'EC2', ec2),
  ...operations('aws', ['list_buckets', 's3_list_buckets'], 'S3', collection('Buckets', bucket)),
  ...operations('supabase', ['list_tables'], '테이블', collection('tables', table)),
  ...operations('sentry', ['search_issues', 'list_issues'], '이슈',
    (value, env) => issues(Array.isArray(value) ? value : env?.issues)),
  ...operations('sentry', ['get_issue_details', 'get_issue'], '이슈 상세', value => issues([value])),
  ...operations('datadog', ['search_datadog_logs', 'search_logs', 'list_logs'], '로그',
    (value, env) => list(env?.data ?? env?.logs ?? value, log, env)),
]
