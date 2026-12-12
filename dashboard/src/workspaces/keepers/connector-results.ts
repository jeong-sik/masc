import { redactJsonValue } from '../../components/primitives/structured-payload'
import { asRecord, asString } from '../../lib/json-coerce'
import { parseUrl } from '../../lib/parse-url'
import {
  collection, date, hasError, isSheetCell, list, meta, nonnegativeInt, operations, serviceLink, single,
  type ConnectorItem, type ConnectorResult, type Row, type SheetResult, type Template,
} from './connector-model'
import { mediaTemplates } from './connector-media'
import { studioTemplates } from './connector-studio'
import { developmentTemplates } from './connector-development'
import { operationsTemplates } from './connector-operations'
import { metricTemplates } from './connector-metrics'
import { documentTemplates } from './connector-documents'
import { workspaceTemplates } from './connector-workspace'

export type { ConnectorResult } from './connector-model'

const templates = new Map<string, Template>([
  ...operations('googlesheets', ['get_values'], '범위 조회', sheet),
  ...operations('atlassian', ['searchConfluenceUsingCql', 'searchConfluence'], 'Confluence 검색', collection('results', page)),
  ...operations('atlassian', ['getConfluencePage'], 'Confluence 페이지', single(page)),
  ...operations('atlassian', ['getConfluenceContent'], 'Confluence 콘텐츠', single(page)),
  ...operations('atlassian', ['searchJiraIssuesUsingJql'], 'Jira 검색', jiraSearch),
  ...operations('atlassian', ['getJiraIssue'], 'Jira 이슈', single(issue)),
  ...operations('atlassian', ['search'], 'Rovo 검색', collection('results', reference)),
  ...operations('atlassian', ['fetch'], 'Rovo 조회', single(reference)),
  ...operations('github', ['search_issues'], '이슈 검색', githubSearch(githubIssue)),
  ...operations('github', ['list_issues'], '이슈 목록', collection('items', githubIssue)),
  ...operations('github', ['issue_read'], '이슈 조회', single(githubIssue)),
  ...operations('github', ['search_pull_requests', 'search_prs'], 'PR 검색', githubSearch(githubPull)),
  ...operations('github', ['list_pull_requests'], 'PR 목록', collection('items', githubPull)),
  ...operations('github', ['pull_request_read', 'get_pr_info'], 'PR 조회', single(githubPull)),
  ...operations('googledrive', ['search_files', 'list_recent_files'], '파일 검색', collection('files', driveFile)),
  ...operations('googledrive', ['get_file_metadata'], '파일 정보', single(driveFile)),
  ...workspaceTemplates,
  ...documentTemplates,
  ...operationsTemplates,
  ...metricTemplates,
  ...studioTemplates,
  ...mediaTemplates,
  ...developmentTemplates,
])

export function connectorTemplate(name: string) {
  return templates.get(name)
}

function sheet(_: unknown, envelope: Row | null): SheetResult | null {
  const range = asString(envelope?.range)
  const rows = envelope?.values
  if (!range || !Array.isArray(rows)
    || (envelope?.majorDimension !== undefined && envelope.majorDimension !== 'ROWS')
    || !rows.every(row => Array.isArray(row) && row.every(isSheetCell))) return null
  return { kind: 'sheet', range, rows }
}

function atlassian(raw: unknown) {
  return serviceLink(raw, '.atlassian.net', 'www.atlassian.com')
}

function pageLink(targets: unknown[], bases: unknown[]): string | null {
  let root: URL | undefined
  for (const input of bases) {
    if (input == null) continue
    const site = atlassian(input)
    if (!site) return null
    const base = new URL(site)
    if (base.pathname.startsWith('//') || (root && root.origin !== base.origin)) return null
    root ??= base
  }
  for (const input of targets) {
    const target = asString(input)
    if (!target) continue
    if (!target.startsWith('/')) {
      const web = atlassian(target)
      return web && (!root || new URL(web).origin === root.origin) ? web : null
    }
    if (!root) continue
    if (target.startsWith('//') || target.includes('\\')) return null
    const path = target.startsWith('/wiki/') ? target : root.pathname.replace(/\/$/, '') + target
    const url = parseUrl(path, root.href)
    return url?.origin === root.origin ? atlassian(url.href) : null
  }
  return null
}

function page(row: Row, envelope: Row | null): ConnectorItem | null {
  const doc = asRecord(row.content) ?? row
  const title = asString(doc.title) ?? asString(row.title)
  const links = asRecord(doc._links)
  const parent = asRecord(row._links)
  const href = pageLink([links?.webui, parent?.webui, row.webUrl, row.url],
    [links?.base, parent?.base, asRecord(envelope?._links)?.base])
  if (!title || !(asString(doc.id) || asString(row.url) || asString(links?.webui) || href)) return null
  const body = asRecord(doc.body)
  if (hasError(doc) || hasError(body)) return null
  const bodyText = asString(doc.body)
    ?? (body?.representation === 'markdown' || body?.format === 'markdown' ? asString(body.value) : undefined)
  const snippet = asString(row.excerpt)?.replaceAll('@@@hl@@@', '').replaceAll('@@@endhl@@@', '')
  const summary = asString(asRecord(doc.summary)?.excerpt)
  const metadata = asRecord(doc.metadata)
  const version = asRecord(doc.version) ?? asRecord(metadata?.version)
  const space = asRecord(doc.space)
  const author = asRecord(version?.by) ?? asRecord(version?.author) ?? asRecord(doc.author) ?? asRecord(asRecord(doc.history)?.createdBy)
  return {
    kind: 'page', title, href,
    metadata: meta({
      space: space?.name ?? asRecord(row.resultGlobalContainer)?.title ?? space?.key,
      author: author?.displayName ?? asString(doc.author),
      words: nonnegativeInt(asRecord(doc.summary)?.wordCount), sections: nonnegativeInt(asRecord(doc.summary)?.sectionCount),
      views: nonnegativeInt(metadata?.totalViews),
      updated: date(row.lastModified ?? version?.when ?? version?.createdAt ?? doc.createdAt),
      version: nonnegativeInt(version?.number),
    }),
    excerpt: snippet ?? summary ?? bodyText ?? asString(doc.description), bodyText,
    textLabel: bodyText ? '문서 본문' : snippet ? '검색 발췌' : summary ? '문서 요약' : '설명',
  }
}

function jiraLink(row: Row, key: string): string | null {
  const direct = atlassian(row.webUrl) ?? atlassian(row.url)
  if (direct) return direct
  const self = atlassian(row.self)
  if (!self) return null
  try {
    return new URL('/browse/' + encodeURIComponent(key), self).href
  } catch {
    // JSON can carry an unpaired surrogate that cannot be URI-encoded.
    return null
  }
}

function jiraSearch(value: unknown, envelope: Row | null) {
  const issues = envelope?.issues
  const group = asRecord(issues)
  if (hasError(group)) return null
  return list(Array.isArray(value) ? value : group?.nodes ?? issues, issue)
}

function issue(row: Row): ConnectorItem | null {
  const fields = asRecord(row.fields) ?? row
  if (hasError(fields)) return null
  const key = asString(row.key)
  const summary = asString(fields.summary)
  if (!key || !summary) return null
  return {
    kind: 'issue', title: key + ' · ' + summary,
    href: jiraLink(row, key),
    metadata: meta({
      project: asRecord(fields.project)?.name, status: asRecord(fields.status)?.name ?? fields.status,
      assignee: asRecord(fields.assignee)?.displayName, updated: date(fields.updated),
      priority: asRecord(fields.priority)?.name, type: asRecord(fields.issuetype)?.name,
    }),
    excerpt: asString(fields.description),
  }
}

function reference(row: Row): ConnectorItem | null {
  const title = asString(row.title)
  const href = atlassian(row.url)
  if (!title || !href) return null
  const metadata = asRecord(row.metadata)
  return {
    kind: 'reference', title, href, metadata: meta({ type: row.type, author: metadata?.author, updated: date(metadata?.updatedAt) }),
    excerpt: asString(row.text) ?? asString(row.excerpt),
  }
}

function githubSearch(decode: typeof githubIssue): Template['decode'] {
  return (value, envelope) => {
    if (envelope?.items != null && envelope.issues != null) return null
    return list(envelope?.items ?? envelope?.issues ?? value, decode)
  }
}

function githubItem(row: Row, kind: 'issue' | 'pull_request'): ConnectorItem | null {
  const title = asString(row.title)
  const number = row.number ?? row.issue_number
  if (!title || !Number.isSafeInteger(number) || Number(number) <= 0) return null
  const ref = (value: unknown) => asString(asRecord(value)?.ref) ?? asString(value)
  const added = nonnegativeInt(row.additions)
  const deleted = nonnegativeInt(row.deletions)
  const labels = Array.isArray(row.labels)
    ? row.labels.map(v => asString(asRecord(v)?.name ?? v)).filter(Boolean).join(', ') : undefined
  const pull = kind === 'pull_request'
  const merged = row.merged === true || date(row.merged_at) || date(asRecord(row.pull_request)?.merged_at)
  const status = pull && merged ? 'merged'
    : pull && row.draft === true && row.state === 'open' ? 'draft' : row.state
  return {
    kind, title: '#' + number + ' · ' + title,
    href: serviceLink(row.html_url ?? row.display_url ?? row.url, 'github.com'),
    metadata: meta({
      status, author: asRecord(row.user)?.login ?? asRecord(row.author)?.login,
      updated: date(row.updated_at ?? row.updatedAt), labels,
      comments: nonnegativeInt(row.comments), files: nonnegativeInt(row.changed_files),
      head: ref(row.head), base: ref(row.base),
      added: added && '+' + added, deleted: deleted && '−' + deleted,
    }), excerpt: asString(row.body),
  }
}

function githubIssue(row: Row) {
  return githubItem(row, asRecord(row.pull_request) ? 'pull_request' : 'issue')
}

function githubPull(row: Row) {
  return githubItem(row, 'pull_request')
}

function driveFile(row: Row): ConnectorItem | null {
  // Drive MCP uses title, viewUrl and fileSize. The REST projection uses
  // name, webViewLink and size. A file reference alone is not a download.
  const title = asString(row.title) ?? asString(row.name)
  if (!title || !asString(row.id)) return null
  const owners = Array.isArray(row.owners) ? asRecord(row.owners[0]) : null
  const folder = row.mimeType === 'application/vnd.google-apps.folder'
  const bytes = row.fileSize ?? row.size
  const size = typeof bytes === 'string' && /^\d+$/.test(bytes) ? bytes : nonnegativeInt(bytes)
  return {
    kind: folder ? 'folder' : 'file', title,
    href: serviceLink(row.viewUrl ?? row.webViewLink, 'drive.google.com', 'docs.google.com'),
    metadata: meta({
      owner: row.ownerName ?? owners?.displayName ?? row.owner,
      updated: date(row.modifiedTime), type: folder ? '폴더' : row.mimeType,
      size: size && size + ' B', access: row.readOnly === true ? '읽기 전용' : undefined,
      editor: row.lastModifyingUserName ?? asRecord(row.lastModifyingUser)?.displayName,
    }),
    excerpt: asString(row.contentSnippet) ?? asString(row.description),
    textLabel: asString(row.description) && asString(row.contentSnippet) ? '파일 설명과 검색 발췌'
      : asString(row.description) ? '파일 설명' : '검색 발췌',
    bodyText: [...new Set([asString(row.description), asString(row.contentSnippet)])].filter(Boolean).join('\n\n') || undefined,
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

function hasLaterPage(current: unknown, pages: unknown) {
  return typeof current === 'number' && Number.isSafeInteger(current) && current > 0
    && typeof pages === 'number' && Number.isSafeInteger(pages) && current < pages
}

// Keep only the presence of a continuation, never the cursor itself.
// Dropbox also returns a cursor on the last page, when has_more is false.
function serviceHasMore(service: Template['service'], row: Row): boolean {
  switch (service) {
    case 'slack': {
      const messages = asRecord(row.messages) ?? row
      const pagination = asRecord(messages.pagination)
      const paging = asRecord(messages.paging)
      return !!asString(pagination?.next_cursor)
        || hasLaterPage(pagination?.page, pagination?.page_count)
        || hasLaterPage(paging?.page, paging?.pages)
    }
    case 'google': {
      const next = asRecord(row.queries)?.nextPage
      return Array.isArray(next) && next.some(entry => asRecord(entry) !== null)
    }
    case 'cloudflare': {
      const info = asRecord(row.result_info)
      return !!asString(info?.cursor) || hasLaterPage(info?.page, info?.total_pages)
    }
    case 'atlassian': return (Array.isArray(row.issues) && row.isLast === false)
      || asRecord(asRecord(row.issues)?.pageInfo)?.hasNextPage === true
    case 'spotify': return !!asString(asRecord(row.tracks)?.next ?? row.next)
    case 'applemusic': return !!asString(asRecord(asRecord(row.results)?.songs)?.next ?? row.next)
    case 'datadog':
      return (Array.isArray(row.logs) && !!asString(row.nextLogId))
        || !!asString(asRecord(asRecord(row.meta)?.page)?.after) || !!asString(asRecord(row.links)?.next)
    default: return false
  }
}

function pageInfo(service: Template['service'], row: Row | null) {
  if (!row) return undefined
  const more = row.has_more === true || row.hasMore === true
    || serviceHasMore(service, row)
    || [row.nextPageToken, row.NextToken, row.ContinuationToken, row['@odata.nextLink'],
      asRecord(row.response_metadata)?.next_cursor, asRecord(row.next_page)?.offset,
      asRecord(row._links)?.next].some(value => !!asString(value))
  const incomplete = row.incompleteSearch === true || row.incomplete_results === true
  return more || incomplete ? { more, incomplete } : undefined
}

export function connectorResult(name: string, content: string): ConnectorResult | null {
  const template = connectorTemplate(name)
  if (!template) return null
  const projected = projectedValue(content)
  const wrapper = asRecord(projected)
  if (hasError(wrapper)) return null
  let value = wrapper && Object.hasOwn(wrapper, 'structuredContent') ? wrapper.structuredContent : projected
  const outer = asRecord(value)
  if (hasError(outer)) return null
  // Rovo can wrap the text response in data. Other providers own that key.
  if (template.service === 'atlassian' && outer && Object.hasOwn(outer, 'data')) {
    if (['results', 'issues', 'id', 'key', 'content'].some(key => Object.hasOwn(outer, key))) return null
    const data = asRecord(outer.data)
    if (outer._links != null && (!data || data._links != null)) return null
    value = data && outer._links != null ? { ...data, _links: outer._links } : outer.data
  }
  const envelope = asRecord(value)
  if (hasError(envelope)) return null
  // Use the original viewer's masking rules before deriving labels,
  // groups, chart data or searchable table cells.
  let masked: unknown
  try {
    masked = redactJsonValue(value)
  } catch {
    return null
  }
  const view = template.decode(masked, asRecord(masked))
  if (!view) return null
  const page = view.kind === 'list' && (view.page ?? pageInfo(template.service, envelope))
  return { service: template.service, operation: template.operation, ...view, ...(page && { page }) }
}
