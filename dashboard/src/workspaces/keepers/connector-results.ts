import { asRecord, asString } from '../../lib/json-coerce'
import { parseUrl } from '../../lib/parse-url'

type Row = Record<string, unknown>

export type ResultKind = 'page' | 'issue' | 'pull_request' | 'file' | 'reference'

export const columnNames = {
  status: '상태', project: '프로젝트', space: '공간', type: '유형', assignee: '담당자',
  author: '작성자', owner: '소유자', updated: '날짜',
}
export type Dimension = keyof typeof columnNames

export interface ConnectorItem {
  readonly kind: ResultKind
  readonly title: string
  readonly href: string | null
  readonly metadata: Readonly<Partial<Record<Dimension, string>>>
  readonly excerpt?: string
}

type Service = 'atlassian' | 'github' | 'googledrive' | 'googlesheets'

interface Template {
  readonly service: Exclude<Service, 'googlesheets'>
  readonly operation: string
  readonly collection?: 'results' | 'issues' | 'items' | 'files'
  readonly decode: (row: Row, envelope: Row | null) => ConnectorItem | null
}

export type SheetCell = string | number | boolean | null
interface SheetTemplate {
  readonly service: 'googlesheets'
  readonly operation: '범위 조회'
}
export type SheetResult = SheetTemplate & {
  readonly range: string
  readonly rows: readonly (readonly SheetCell[])[]
}
export type ConnectorResult = SheetResult
  | (Pick<Template, 'service' | 'operation'> & { readonly items: readonly ConnectorItem[] })

export const serviceName: Record<Service, string> = {
  atlassian: 'Atlassian', github: 'GitHub', googledrive: 'Google Drive', googlesheets: 'Google Sheets',
}

// These are the complete names recorded by Keeper_identity_tools.model_tool_name.
// Match a declared operation before inspecting any remote content. A similarly
// shaped result from an unrelated tool must keep the ordinary result viewer.
const confluence: Template = { service: 'atlassian', operation: 'Confluence 검색', collection: 'results', decode: page }
const jira: Template = { service: 'atlassian', operation: 'Jira 검색', collection: 'issues', decode: issue }
const githubIssues: Template = { service: 'github', operation: '이슈 검색', collection: 'items', decode: githubIssue }
const githubPulls: Template = { service: 'github', operation: 'PR 검색', collection: 'items', decode: githubPull }
const templates = new Map<string, Template | SheetTemplate>([
  ['googlesheets_get_values', { service: 'googlesheets', operation: '범위 조회' }],
  ['atlassian_searchConfluenceUsingCql', confluence],
  ['atlassian_searchConfluence', confluence],
  ['atlassian_getConfluencePage', { service: 'atlassian', operation: 'Confluence 페이지', decode: page }],
  ['atlassian_getConfluenceContent', { service: 'atlassian', operation: 'Confluence 콘텐츠', decode: page }],
  ['atlassian_searchJiraIssuesUsingJql', jira],
  ['atlassian_getJiraIssue', { service: 'atlassian', operation: 'Jira 이슈', decode: issue }],
  ['atlassian_search', { service: 'atlassian', operation: 'Rovo 검색', collection: 'results', decode: reference }],
  ['atlassian_fetch', { service: 'atlassian', operation: 'Rovo 조회', decode: reference }],
  ['github_search_issues', githubIssues],
  ['github_list_issues', { ...githubIssues, operation: '이슈 목록' }],
  ['github_issue_read', { service: 'github', operation: '이슈 조회', decode: githubIssue }],
  ['github_search_pull_requests', githubPulls],
  ['github_list_pull_requests', { ...githubPulls, operation: 'PR 목록' }],
  ['github_pull_request_read', { service: 'github', operation: 'PR 조회', decode: githubPull }],
  ['googledrive_search_files', { service: 'googledrive', operation: '파일 검색', collection: 'files', decode: driveFile }],
  ['googledrive_get_file_metadata', { service: 'googledrive', operation: '파일 정보', decode: driveFile }],
])

export function connectorTemplate(name: string) {
  return templates.get(name)
}

function meta(fields: Partial<Record<Dimension, unknown>>): ConnectorItem['metadata'] {
  return Object.fromEntries(Object.entries(fields).flatMap(([key, raw]) => {
    const value = asString(raw)
    return value === undefined ? [] : [[key, value]]
  }))
}

function date(value: unknown): string | undefined {
  const text = asString(value)
  if (!text || !Number.isFinite(Date.parse(text))) return undefined
  // Keep the date as supplied by the service, including its original time zone.
  return text.split('T', 1)[0]
}

// No remote icons, HTML or URL handlers. Links leave the app only for
// HTTPS destinations owned by the service that produced this result.
function link(service: Template['service'], raw: unknown): string | null {
  const url = typeof raw === 'string' ? parseUrl(raw) : null
  if (!url || url.protocol !== 'https:' || url.username || url.password || url.port) return null
  switch (service) {
    case 'atlassian':
      return url.hostname.endsWith('.atlassian.net') || url.hostname === 'www.atlassian.com' ? url.href : null
    case 'github':
      return url.hostname === 'github.com' ? url.href : null
    case 'googledrive':
      return url.hostname === 'drive.google.com' || url.hostname === 'docs.google.com' ? url.href : null
  }
}

function page(row: Row, envelope: Row | null): ConnectorItem | null {
  const doc = asRecord(row.content) ?? row
  const title = asString(doc.title) ?? asString(row.title)
  const links = asRecord(doc._links)
  if (!title || !(asString(doc.id) || asString(row.url) || asString(links?.webui))) return null
  const base = link('atlassian', links?.base ?? asRecord(envelope?._links)?.base)
  const target = asString(links?.webui) ?? asString(row.url)
  const relative = base && target?.startsWith('/') && !target.startsWith('//')
    ? target.startsWith('/wiki/') ? new URL(target, base).href : base.replace(/\/$/, '') + target
    : target
  const version = asRecord(doc.version)
  const space = asRecord(doc.space)
  const author = asRecord(version?.by) ?? asRecord(doc.author) ?? asRecord(asRecord(doc.history)?.createdBy)
  return {
    kind: 'page', title, href: link('atlassian', relative),
    metadata: meta({
      space: space?.name ?? asRecord(row.resultGlobalContainer)?.title ?? space?.key,
      author: author?.displayName ?? asString(doc.author),
      updated: date(row.lastModified ?? version?.when ?? version?.createdAt ?? doc.createdAt),
    }),
    excerpt: asString(row.excerpt)?.replaceAll('@@@hl@@@', '').replaceAll('@@@endhl@@@', '')
      ?? asString(doc.body) ?? asString(doc.description),
  }
}

function jiraLink(row: Row, key: string): string | null {
  const direct = link('atlassian', row.url)
  if (direct) return direct
  const self = link('atlassian', row.self)
  if (!self) return null
  try {
    return new URL('/browse/' + encodeURIComponent(key), self).href
  } catch {
    // JSON can carry an unpaired surrogate that cannot be URI-encoded.
    return null
  }
}

function issue(row: Row): ConnectorItem | null {
  const fields = asRecord(row.fields) ?? row
  const key = asString(row.key)
  const summary = asString(fields.summary)
  if (!key || !summary) return null
  return {
    kind: 'issue', title: key + ' · ' + summary,
    href: jiraLink(row, key),
    metadata: meta({
      project: asRecord(fields.project)?.name, status: asRecord(fields.status)?.name ?? fields.status,
      assignee: asRecord(fields.assignee)?.displayName, updated: date(fields.updated),
    }),
    excerpt: asString(fields.description),
  }
}

function reference(row: Row): ConnectorItem | null {
  const title = asString(row.title)
  const href = link('atlassian', row.url)
  if (!title || !href) return null
  const metadata = asRecord(row.metadata)
  return {
    kind: 'reference', title, href, metadata: meta({ type: row.type, author: metadata?.author, updated: date(metadata?.updatedAt) }),
    excerpt: asString(row.text) ?? asString(row.excerpt),
  }
}

function githubItem(row: Row, kind: 'issue' | 'pull_request'): ConnectorItem | null {
  const title = asString(row.title)
  if (!title || !Number.isSafeInteger(row.number) || Number(row.number) <= 0) return null
  return {
    kind, title: '#' + row.number + ' · ' + title, href: link('github', row.html_url ?? row.url),
    metadata: meta({
      status: row.state, author: asRecord(row.user)?.login ?? asRecord(row.author)?.login,
      updated: date(row.updated_at ?? row.updatedAt),
    }),
    excerpt: asString(row.body),
  }
}

function githubIssue(row: Row) {
  return githubItem(row, asRecord(row.pull_request) ? 'pull_request' : 'issue')
}

function githubPull(row: Row) {
  return githubItem(row, 'pull_request')
}

function driveFile(row: Row): ConnectorItem | null {
  const title = asString(row.name)
  if (!title || !asString(row.id)) return null
  const owner = Array.isArray(row.owners) ? asRecord(row.owners[0]) : null
  return {
    kind: 'file', title, href: link('googledrive', row.webViewLink),
    metadata: meta({ owner: owner?.displayName, updated: date(row.modifiedTime), type: row.mimeType }),
    excerpt: asString(row.description),
  }
}

// Keeper_mcp_content.project joins public text blocks with newlines. A
// structured value repeated by a text block is kept only there, possibly
// beside prose. A distinct one has an explicit final line. Never consult
// the private MCP audit attachment or choose among competing JSON blocks.
function projectedValue(text: string): unknown {
  const lines = text.trim().split('\n')
  const last = lines.at(-1) ?? ''
  const prefix = 'structuredContent: '
  try {
    if (last.startsWith(prefix)) return JSON.parse(last.slice(prefix.length))
    const first = lines.findIndex(line => {
      const start = line.trimStart()[0]
      return start === '{' || start === '['
    })
    if (first === -1) return null
    let end = lines.length
    while (end > first) {
      const tail = lines[end - 1]!.trim()
      if (tail.endsWith('}') || tail.endsWith(']')) break
      if (tail.startsWith('{') || tail.startsWith('[')) return null
      end--
    }
    return JSON.parse(lines.slice(first, end).join('\n'))
  } catch {
    return null
  }
}

function hasError(row: Row | null) {
  return !!row && ((Object.hasOwn(row, 'isError') && row.isError !== false)
    || row.error != null || (row.errors != null && (!Array.isArray(row.errors) || row.errors.length > 0)))
}

export function connectorResult(name: string, content: string): ConnectorResult | null {
  const template = connectorTemplate(name)
  if (!template) return null
  const projected = projectedValue(content)
  const wrapper = asRecord(projected)
  if (hasError(wrapper)) return null
  const value = wrapper && Object.hasOwn(wrapper, 'structuredContent') ? wrapper.structuredContent : projected
  const envelope = asRecord(value)
  if (hasError(envelope)) return null
  if (template.service === 'googlesheets') {
    const range = asString(envelope?.range)
    const rows = envelope?.values
    if (!range || !Array.isArray(rows)
      || (envelope?.majorDimension !== undefined && envelope.majorDimension !== 'ROWS')
      || !rows.every(row => Array.isArray(row) && row.every(cell =>
        cell === null || typeof cell === 'string' || typeof cell === 'boolean'
        || (typeof cell === 'number' && Number.isFinite(cell) && Math.abs(cell) <= Number.MAX_SAFE_INTEGER)))) return null
    return { ...template, range, rows }
  }
  const rows = template.collection
    ? (Array.isArray(value) ? value : envelope?.[template.collection])
    : [value]
  if (!Array.isArray(rows)) return null
  const items: ConnectorItem[] = []
  for (const raw of rows) {
    const row = asRecord(raw)
    if (!row || hasError(row)) return null
    const item = template.decode(row, envelope)
    if (!item) return null
    items.push(item)
  }
  return { service: template.service, operation: template.operation, items }
}
