import { redactJsonValue } from '../../components/primitives/structured-payload'
import { asRecord, asString } from '../../lib/json-coerce'
import { publicToolOutput } from './connector-mcp'
import { atlassianTemplates } from './connector-atlassian'
import {
  collection, date, hasError, isSheetCell, list, markdownBody, meta, nonnegativeInt, operations, serviceLink, single,
  type ConnectorItem, type ConnectorPerson, type ConnectorResult, type Row, type SheetResult, type Template,
} from './connector-model'
import { mediaTemplates, resultImage } from './connector-media'
import { studioTemplates } from './connector-studio'
import { githubDiffText, recordedChanges } from './connector-changes'
import { githubPerson, repositoryTemplates } from './connector-repository'
import { developmentTemplates } from './connector-development'
import { operationsTemplates } from './connector-operations'
import { metricTemplates } from './connector-metrics'
import { driveFetchProjection, driveTextTemplates, embeddedDocument } from './connector-text-documents'
import { documentTemplates } from './connector-documents'
import { workspaceTemplates } from './connector-workspace'

export type { ConnectorResult } from './connector-model'

const templates = new Map<string, Template>([
  ...operations('googlesheets', ['get_values'], '범위 조회', sheet),
  ...atlassianTemplates,
  ...operations('github', ['search_issues'], '이슈 검색', githubSearch(githubIssue)),
  ...operations('github', ['list_issues'], '이슈 목록', collection('items', githubIssue)),
  ...operations('github', ['issue_read'], '이슈 조회', single(githubIssue)),
  ...operations('github', ['fetch_issue'], '이슈 조회', githubFetch('issue')),
  ...operations('github', ['search_pull_requests', 'search_prs'], 'PR 검색', githubSearch(githubPull)),
  ...operations('github', ['list_pull_requests'], 'PR 목록', collection('items', githubPull)),
  ...operations('github', ['pull_request_read', 'get_pr_info'], 'PR 조회', githubRead),
  ...operations('github', ['fetch_pr'], 'PR 조회', githubFetch('pull_request')),
  ...operations('googledrive', ['search_files', 'list_recent_files'], '파일 검색', collection('files', driveFile)),
  ...operations('googledrive', ['get_file_metadata'], '파일 정보', single(driveFile)),
  ...workspaceTemplates,
  ...documentTemplates,
  ...driveTextTemplates,
  ...operationsTemplates,
  ...metricTemplates,
  ...studioTemplates,
  ...mediaTemplates,
  ...developmentTemplates,
  ...repositoryTemplates,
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

function githubSearch(decode: typeof githubIssue): Template['decode'] {
  return (value, envelope) => {
    if (envelope?.items != null && envelope.issues != null) return null
    return list(envelope?.items ?? envelope?.issues ?? value, decode)
  }
}

function githubPeople(field: 'reviewer' | 'assignee', entries: unknown) {
  if (!Array.isArray(entries)) return []
  return entries.flatMap(entry => githubPerson(field, entry) ?? [])
}

// Cards and table cells use bylines. Chart groups use the recorded logins,
// including when a person changed their display name between results.
function githubLogin(person: ConnectorPerson) {
  return person.handle ?? person.name
}

function githubLogins(people: ConnectorPerson[]) {
  return [...new Set(people.map(githubLogin))].sort().join(', ')
}

function githubArgs(input: unknown) {
  if (typeof input !== 'string') return asRecord(input)
  try { return asRecord(JSON.parse(input)) } catch { return null }
}

function githubRead(value: unknown, row: Row | null, input?: unknown) {
  if (Array.isArray(value)) return recordedChanges({ files: value })
  if (!row) return null
  const number = row.number ?? row.issue_number ?? row.pr_number
  if (number == null) return recordedChanges(row)
  if (!githubNumber(number)) return null
  const href = githubFetchLink(row, {}, githubArgs(input), 'pull_request')
  if (asString(row.title) || asString(row.display_title)) {
    return list([row], item => githubItem(item, 'pull_request', {}, href))
  }
  // A compact PR response may contain only its number and the patch.
  const changes = recordedChanges(row)
  return changes && { ...changes, title: '#' + number, href: href ?? undefined }
}

function githubFetch(field: 'issue' | 'pull_request'): Template['decode'] {
  return (_, wrapper, input) => {
    if (!wrapper) return null
    const args = githubArgs(input)
    return list([wrapper[field]], row => {
      const kind = asRecord(row.pull_request) ? 'pull_request' : field
      return githubItem(row, kind, wrapper, githubFetchLink(row, wrapper, args, field))
    })
  }
}

// In fetch results the nested URL can be an API endpoint. It corroborates
// the identity but only an observed browser URL can become the destination.
function githubFetchLink(row: Row, wrapper: Row, args: Row | null, field: 'issue' | 'pull_request') {
  const number = row.number ?? row.issue_number ?? row.pr_number ?? wrapper.number ?? wrapper.issue_number ?? wrapper.pr_number
  const requested = field === 'issue' ? [args?.issue_number] : [args?.pr_number, args?.pullNumber]
  if ([...requested, row.issue_number, row.pr_number, wrapper.number, wrapper.issue_number, wrapper.pr_number].some(value =>
    value != null && value !== number && value !== String(number))) return null
  const base = asRecord(asRecord(row.base)?.repo) ?? asRecord(row.repository)
  const repos = [args?.repo_full_name, args?.repository_full_name, row.repo_full_name, row.repository_full_name,
    base?.full_name, asString(row.repository), wrapper.repo_full_name, wrapper.repository_full_name,
    asRecord(wrapper.repository)?.full_name, asString(wrapper.repository)]
  const owner = asString(args?.owner)
  const repo = asString(args?.repo)
  if (owner && repo) repos.push(owner + '/' + repo)
  if (args?.repository_id != null && base?.id != null && args.repository_id !== base.id) return null
  for (const raw of [args?.repository_url, row.repository_url]) {
    if (raw == null) continue
    const url = serviceLink(raw, 'github.com', 'api.github.com')
    const slug = url?.match(/^https:\/\/(?:github\.com|api\.github\.com\/repos)\/([\w.-]+\/[\w.-]+)(?:[/?#]|$)/)?.[1]
    if (!slug) return null
    repos.push(slug)
  }
  let href: string | null = null
  for (const raw of [row.html_url, row.display_url, wrapper.display_url, wrapper.html_url, row.url, wrapper.url]) {
    const url = serviceLink(raw, 'github.com', 'api.github.com')
    if (!url) continue
    const { hostname, pathname } = new URL(url)
    const browser = hostname === 'github.com'
    const match = browser ? pathname.match(/^\/([\w.-]+\/[\w.-]+)\/(pull|issues)\/(\d+)(\/files)?\/?$/)
      : pathname.match(/^\/repos\/([\w.-]+\/[\w.-]+)\/(pulls|issues)\/(\d+)\/?$/)
    if (!match) continue
    if (match[3] !== String(number) || (match[4] && match[2] !== 'pull')) return null
    repos.push(match[1])
    const compatible = match[2] === 'issues' ? field === 'issue' : field === 'pull_request' || !!asRecord(row.pull_request)
    if (browser && compatible) href ??= url
  }
  return new Set(repos.flatMap(value => asString(value)?.toLowerCase() ?? [])).size === 1 ? href : null
}

function githubNumber(value: unknown) {
  return typeof value === 'number' && Number.isSafeInteger(value) && value > 0
}

function githubItem(row: Row, kind: 'issue' | 'pull_request', wrapper?: Row, verifiedHref?: string | null): ConnectorItem | null {
  const displayTitle = asString(row.display_title) ?? asString(wrapper?.display_title)
  const title = asString(row.title) ?? asString(wrapper?.title) ?? displayTitle
  const number = row.number ?? row.issue_number ?? row.pr_number
    ?? wrapper?.number ?? wrapper?.issue_number ?? wrapper?.pr_number
  if (!title || !githubNumber(number)) return null
  const ref = (value: unknown) => asString(asRecord(value)?.ref) ?? asString(value)
  const added = nonnegativeInt(row.additions)
  const deleted = nonnegativeInt(row.deletions)
  const tags = Array.isArray(row.labels)
    ? row.labels.map(v => asString(asRecord(v)?.name ?? v)).filter((label): label is string => !!label) : []
  const author = githubPerson('author', row.user) ?? githubPerson('author', row.author)
  const reviewers = kind === 'pull_request' ? githubPeople('reviewer', row.requested_reviewers) : []
  const assignees = githubPeople('assignee', row.assignees ?? [row.assignee])
  const pull = kind === 'pull_request'
  const merged = row.merged === true || date(row.merged_at) || date(asRecord(row.pull_request)?.merged_at)
  const status = pull && merged ? 'merged'
    : pull && row.draft === true && row.state === 'open' ? 'draft' : row.state
  const href = wrapper ? verifiedHref ?? null : githubFetchLink(row, {}, null, kind)
  const repository = href && new URL(href).pathname.match(/^\/([^/]+\/[^/]+)\/(?:pull|issues)\/\d+\/?$/)?.[1]
  return {
    kind, title: '#' + number + ' · ' + title,
    href, tags,
    people: [...(author ? [author] : []), ...reviewers, ...assignees],
    metadata: meta({
      status, author: author && githubLogin(author), project: repository,
      reviewer: githubLogins(reviewers), assignee: githubLogins(assignees),
      updated: date(row.updated_at ?? row.updatedAt), labels: tags.join(', '),
      comments: nonnegativeInt(row.comments), files: nonnegativeInt(row.changed_files),
      head: ref(row.head), base: ref(row.base),
      added: added && '+' + added, deleted: deleted && '−' + deleted,
    }),
    bodyFormat: 'markdown', bodyText: markdownBody(row.body),
    changes: pull ? recordedChanges({
      diff: row.diff ?? wrapper?.diff, files: row.files ?? wrapper?.files,
      changed_files: row.changed_files ?? wrapper?.changed_files,
      display_title: displayTitle, display_url: href,
      truncated: row.truncated === true || wrapper?.truncated === true,
      too_large: row.too_large === true || wrapper?.too_large === true,
      has_more: row.has_more === true || wrapper?.has_more === true,
    }) ?? undefined : undefined,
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
  const mime = asString(row.mimeType) ?? asString(row.mime_type)
  const folder = mime === 'application/vnd.google-apps.folder' || row.file_or_folder === 'folder'
  const owner = asString(row.ownerName) ?? asString(owners?.displayName) ?? asString(row.owner)
  const editor = asRecord(row.lastModifyingUser)
  const lastEditor = asString(row.lastModifyingUserName) ?? asString(editor?.displayName)
  const people: ConnectorPerson[] = []
  const addPerson = (field: 'editor' | 'owner', name: string | undefined, user: Row | null) => {
    if (!name || name === '[REDACTED]') return
    const avatar = name === asString(user?.displayName) && !hasError(user)
      ? resultImage(user?.photoLink, '.googleusercontent.com') : undefined
    people.push({ field, name, avatar })
  }
  addPerson('owner', owner, owners)
  addPerson('editor', lastEditor, editor)
  const thumbnail = !folder ? resultImage(row.thumbnailLink, '.googleusercontent.com', 'drive.google.com') : undefined
  const bytes = row.fileSize ?? row.size
  const size = typeof bytes === 'string' && /^\d+$/.test(bytes) ? bytes : nonnegativeInt(bytes)
  return {
    kind: folder ? 'folder' : 'file', title,
    href: serviceLink(row.viewUrl ?? row.webViewLink ?? row.display_url ?? row.url, 'drive.google.com', 'docs.google.com'),
    people,
    files: thumbnail ? [{ name: title, thumbnail }] : [],
    metadata: meta({
      owner,
      updated: date(row.modifiedTime ?? row.modified_time), type: folder ? '폴더' : mime,
      size: size && size + ' B', access: row.readOnly === true ? '읽기 전용' : undefined,
      editor: lastEditor,
    }),
    excerpt: asString(row.contentSnippet) ?? asString(row.description),
    textLabel: asString(row.description) && asString(row.contentSnippet) ? '파일 설명과 검색 발췌'
      : asString(row.description) ? '파일 설명' : '검색 발췌',
    bodyText: [...new Set([asString(row.description), asString(row.contentSnippet)])].filter(Boolean).join('\n\n') || undefined,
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
    || [row.nextPageToken, row.next_page_token, row.NextToken, row.ContinuationToken, row['@odata.nextLink'],
      asRecord(row.response_metadata)?.next_cursor, asRecord(row.next_page)?.offset,
      asRecord(row._links)?.next].some(value => !!asString(value))
  const incomplete = row.incompleteSearch === true || row.incomplete_results === true
    || (row.truncated === true && ['googlecalendar', 'gmail', 'microsoft', 'resend'].includes(service))
  return more || incomplete ? { more, incomplete } : undefined
}

export function connectorResult(name: string, content: string | Row, input?: unknown): ConnectorResult | null {
  const template = connectorTemplate(name)
  if (!template) return null
  const read = name === 'github_pull_request_read'
  const method = read ? githubArgs(input)?.method : undefined
  const readsDiff = name === 'github_get_pr_diff' || (read && (method === undefined || method === 'get_diff'))
  // Flattened resource bodies no longer carry the audience. Do not
  // reinterpret their contents as a new document or a patch.
  if (typeof content === 'string' && (template.documentSource || readsDiff)
    && /^[ \t]*MCP resource reference: /m.test(content)) return null
  const output = publicToolOutput(content, {
    providerContent: name === 'googledrive_fetch' ? driveFetchProjection : undefined,
    plainText: readsDiff ? githubDiffText : undefined,
  })
  if (!output) return null
  let value = output.value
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
  const view = template.documentSource === 'embedded' && output.documents
    ? embeddedDocument(output.documents)
    : template.decode(masked, asRecord(masked), input, output.images)
  if (!view) return null
  // Rovo can return the continuation beside data. Prefer the nested page's
  // fields when present, without copying the wrapper into the card.
  const pageSource = outer && outer !== envelope ? { ...outer, ...envelope } : envelope
  const page = view.kind === 'list' && (view.page ?? pageInfo(template.service, pageSource))
  const supplementary = view.kind !== 'images' && output.images
  return { service: template.service, operation: template.operation, ...view, ...(page && { page }),
    ...(supplementary && { supplementalImages: supplementary }) }
}
