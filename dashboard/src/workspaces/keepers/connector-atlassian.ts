import { isSecretJsonKey, isSecretJsonValue } from '../../components/primitives/structured-payload'
import { asRecord, asString } from '../../lib/json-coerce'
import { parseUrl } from '../../lib/parse-url'
import { inlineRaster } from './connector-media'
import {
  collection, date, hasError, list, meta, nonnegativeInt, operations, serviceLink, single,
  type ConnectorBody, type ConnectorFile, type ConnectorItem, type ConnectorPerson, type Row,
} from './connector-model'

export const atlassianTemplates = [
  ...operations('atlassian', ['searchConfluenceUsingCql', 'searchConfluence'], 'Confluence 검색', collection('results', page)),
  ...operations('atlassian', ['getConfluencePage'], 'Confluence 페이지', pageDetail),
  ...operations('atlassian', ['getConfluenceContent'], 'Confluence 콘텐츠', pageDetail),
  ...operations('atlassian', ['searchJiraIssuesUsingJql'], 'Jira 검색', jiraSearch),
  ...operations('atlassian', ['getJiraIssue'], 'Jira 이슈', jiraDetail),
  ...operations('atlassian', ['search'], 'Rovo 검색', collection('results', reference)),
  ...operations('atlassian', ['fetch'], 'Rovo 조회', single(reference)),
]

function safeLink(raw: unknown, ...hosts: string[]) {
  const url = serviceLink(raw, ...hosts)
  if (!url || isSecretJsonValue(url)) return null
  const parsed = new URL(url)
  for (const [key, value] of parsed.searchParams) {
    if (isSecretJsonKey(key) || isSecretJsonValue(value)) return null
  }
  return url
}

export function atlassianLink(raw: unknown) {
  return safeLink(raw, '.atlassian.net', 'www.atlassian.com')
}

// Use a site only when the recorded call names a literal tenant host or URL.
// UUIDs, projects and other calls do not establish a tenant.
function invocation(input: unknown): Row | null {
  if (typeof input !== 'string') return asRecord(input)
  try { return asRecord(JSON.parse(input)) } catch { return null }
}

function siteOrigin(input: Row | null) {
  const id = asString(input?.cloudId)
  if (!id) return
  const raw = /^[a-z0-9-]+\.atlassian\.net$/i.test(id) ? 'https://' + id : id
  const href = safeLink(raw, '.atlassian.net')
  if (!href) return
  const site = new URL(href)
  if (!site.search && !site.hash && ['/', '/wiki', '/wiki/'].includes(site.pathname)) return site.origin
  return undefined
}

function pageLink(targets: unknown[], bases: unknown[]): string | null {
  let root: URL | undefined
  for (const input of bases) {
    if (input == null) continue
    const site = atlassianLink(input)
    if (!site) return null
    const base = new URL(site)
    if (base.pathname.startsWith('//') || (root && root.origin !== base.origin)) return null
    root ??= base
  }
  for (const input of targets) {
    const target = asString(input)
    if (!target) continue
    if (!target.startsWith('/')) {
      const web = atlassianLink(target)
      return web && (!root || new URL(web).origin === root.origin) ? web : null
    }
    if (!root) continue
    if (target.startsWith('//') || target.includes('\\')) return null
    const path = target.startsWith('/wiki/') ? target : root.pathname.replace(/\/$/, '') + target
    const url = parseUrl(path, root.href)
    return url?.origin === root.origin ? atlassianLink(url.href) : null
  }
  return null
}

function image(value: unknown, base?: string) {
  const source = asString(value)
  if (!source) return
  if (source.startsWith('data:')) return inlineRaster(source)
  return safeLink(source, 'avatar-management--avatars.us-west-2.prod.public.atl-paas.net')
    ?? pageLink([source], [base]) ?? undefined
}

function identity(field: ConnectorPerson['field'], person: unknown, base?: string): ConnectorPerson[] {
  const user = asRecord(person)
  const name = asString(user?.displayName) ?? asString(user?.publicName) ?? asString(person)
  if (!name || name === '[REDACTED]' || hasError(user)) return []
  const avatars = asRecord(user?.avatarUrls)
  const raw = avatars?.['48x48'] ?? avatars?.['32x32'] ?? avatars?.['24x24'] ?? asRecord(user?.profilePicture)?.path
  const avatar = image(raw, base)
  const href = pageLink([user?.webUrl, asRecord(user?._links)?.webui], [base]) ?? undefined
  return [{ field, name, avatar, href }]
}

function files(input: unknown, base?: string): ConnectorFile[] {
  if (!Array.isArray(input)) return []
  return input.flatMap(raw => {
    const file = asRecord(raw)
    const name = asString(file?.filename) ?? asString(file?.title)
    if (!file || !name || hasError(file)) return []
    const links = asRecord(file._links)
    const href = pageLink([file.content, links?.webui, links?.download], [base]) ?? undefined
    const thumbnail = image(file.thumbnail ?? links?.thumbnail, base)
    return [{ name, href, thumbnail }]
  })
}

function labels(values: unknown): string[] {
  if (!Array.isArray(values)) return []
  return [...new Set(values.flatMap(raw => {
    const name = asString(asRecord(raw)?.name) ?? asString(raw)
    return name && name !== '[REDACTED]' ? [name] : []
  }))]
}

function richBody(raw: unknown, format?: unknown): ConnectorBody | undefined {
  const body = asRecord(raw)
  if (hasError(body)) return
  if (body?.type === 'doc' && Array.isArray(body.content)) return { format: 'adf', content: body.content }
  const section = asRecord(body?.view) ?? asRecord(body?.storage) ?? body
  const text = asString(raw) ?? asString(section?.value)
  if (!text || hasError(section)) return
  const kind = section?.representation ?? section?.format ?? format
  if (kind === 'html' || kind === 'storage' || kind === 'view') return { format: 'html', text }
  if (kind === 'markdown' || kind === undefined) return { format: 'markdown', text }
  return undefined
}

function pageDetail(value: unknown, envelope: Row | null, input?: unknown) {
  const result = list([value], page, envelope)
  const item = result?.items[0]
  if (!item || item.href || !envelope) return result
  const doc = asRecord(envelope.content) ?? envelope
  const id = asString(doc.id)
  // A conflicting or malformed result URL must stay unlinked.
  if (!id || doc._links || envelope._links || envelope.webUrl || envelope.url) return result
  const args = invocation(input)
  const href = atlassianLink(args?.contentUrl)
  if (!href) return result
  const url = new URL(href)
  const site = siteOrigin(args)
  const path = url.pathname.match(/^\/wiki\/(?:spaces\/[^/]+\/)?pages\/(\d+)(?:\/|$)/)
  if (path?.[1] !== id || (site && site !== url.origin)) return result
  return { ...result, items: [{ ...item, href }] }
}

function page(row: Row, envelope: Row | null): ConnectorItem | null {
  const doc = asRecord(row.content) ?? row
  const title = asString(doc.title) ?? asString(row.title)
  const links = asRecord(doc._links)
  const parent = asRecord(row._links)
  const site = asRecord(envelope?._links)?.base
  const href = pageLink([links?.webui, parent?.webui, row.webUrl, row.url], [links?.base, parent?.base, site])
  if (!title || !(asString(doc.id) || asString(row.url) || asString(links?.webui) || href)) return null
  if (hasError(doc) || hasError(asRecord(doc.body))) return null
  const base = href ? new URL('/wiki', href).href : undefined
  const body = richBody(doc.body, doc.bodyFormat ?? doc.appliedContentFormat)
  const bodyText = body?.format === 'markdown' ? body.text : undefined
  const snippet = asString(row.excerpt)?.replaceAll('@@@hl@@@', '').replaceAll('@@@endhl@@@', '')
  const summary = asString(asRecord(doc.summary)?.excerpt)
  const metadata = asRecord(doc.metadata)
  const version = asRecord(doc.version) ?? asRecord(metadata?.version)
  const space = asRecord(doc.space)
  const author = doc.author ?? asRecord(doc.history)?.createdBy
  const editor = version?.by ?? version?.author
  const people = [...identity('editor', editor, base), ...identity('author', author, base)]
  const media = files(asRecord(asRecord(doc.children)?.attachment)?.results ?? doc.attachments, base)
  return {
    kind: 'page', title, href, people, files: media, body, bodyText,
    titleEmoji: asString(metadata?.titleEmoji),
    tags: labels(asRecord(metadata?.labels)?.results ?? doc.labels),
    parentTitle: asString(asRecord(row.resultParentContainer)?.title),
    metadata: meta({
      space: space?.name ?? asRecord(row.resultGlobalContainer)?.title ?? space?.key,
      editor: people.find(person => person.field === 'editor')?.name,
      author: people.find(person => person.field === 'author')?.name,
      words: nonnegativeInt(asRecord(doc.summary)?.wordCount), sections: nonnegativeInt(asRecord(doc.summary)?.sectionCount),
      views: nonnegativeInt(metadata?.totalViews),
      updated: date(row.lastModified ?? version?.when ?? version?.createdAt ?? doc.createdAt ?? metadata?.createdAt),
      version: nonnegativeInt(version?.number),
    }),
    excerpt: snippet ?? summary ?? bodyText ?? asString(doc.description),
    textLabel: snippet ? '검색 발췌' : summary ? '문서 요약' : bodyText ? '문서 본문' : '설명',
  }
}

function jiraLink(row: Row, key: string, site?: string): string | null {
  const direct = atlassianLink(row.webUrl) ?? atlassianLink(row.url)
  const self = atlassianLink(row.self)
  if (site && [direct, self].some(url => url && new URL(url).origin !== site)) return null
  if (direct) return !self || new URL(direct).origin === new URL(self).origin ? direct : null
  if (!self && (row.webUrl || row.self || row.url)) return null
  const root = self ?? site
  if (!root || !/^[\p{L}\p{N}_]+-\d+$/u.test(key)) return null
  return new URL('/browse/' + encodeURIComponent(key), root).href
}

function jiraSearch(value: unknown, envelope: Row | null, input?: unknown) {
  const issues = envelope?.issues
  const group = asRecord(issues)
  if (hasError(group)) return null
  const site = siteOrigin(invocation(input))
  return list(Array.isArray(value) ? value : group?.nodes ?? issues, row => issue(row, envelope, site))
}

// The structured Rovo projection also wraps a single issue in issues.nodes.
function jiraDetail(value: unknown, envelope: Row | null, input?: unknown) {
  if (!envelope?.issues) return list([value], row => issue(row, envelope, siteOrigin(invocation(input))))
  if (envelope.key || envelope.fields) return null
  const group = jiraSearch(value, envelope, input)
  return group?.items.length === 1 ? group : null
}

function issue(row: Row, envelope: Row | null, site?: string): ConnectorItem | null {
  const fields = asRecord(row.fields) ?? row
  if (hasError(fields)) return null
  const key = asString(row.key)
  const summary = asString(fields.summary)
  if (!key || !summary) return null
  const href = jiraLink(row, key, site)
  const base = href ? new URL(href).origin : undefined
  const people = [...identity('assignee', fields.assignee, base), ...identity('reporter', fields.reporter, base)]
  const status = asRecord(fields.status)
  const media = files(fields.attachment, base)
  const body = richBody(fields.description, row.appliedContentFormat ?? envelope?.appliedContentFormat)
  return {
    kind: 'issue', title: key + ' · ' + summary, href, people, files: media, body,
    tags: labels(fields.labels),
    statusCategory: asString(asRecord(status?.statusCategory)?.key),
    parentTitle: asString(asRecord(asRecord(fields.parent)?.fields)?.summary),
    metadata: meta({
      project: asRecord(fields.project)?.name, status: status?.name ?? fields.status,
      assignee: people.find(person => person.field === 'assignee')?.name,
      reporter: people.find(person => person.field === 'reporter')?.name,
      updated: date(fields.updated), due: date(fields.duedate),
      priority: asRecord(fields.priority)?.name, type: asRecord(fields.issuetype)?.name,
      comments: nonnegativeInt(asRecord(fields.comment)?.total),
      attachments: Array.isArray(fields.attachment) ? nonnegativeInt(fields.attachment.length) : undefined,
    }),
    excerpt: body?.format === 'markdown' ? body.text : undefined,
  }
}

function reference(row: Row): ConnectorItem | null {
  const title = asString(row.title)
  const href = atlassianLink(row.url)
  if (!title || !href) return null
  const metadata = asRecord(row.metadata)
  const people = identity('author', metadata?.author)
  return {
    kind: 'reference', title, href, people,
    metadata: meta({ type: row.type, author: people[0]?.name, updated: date(metadata?.updatedAt) }),
    excerpt: asString(row.text) ?? asString(row.excerpt),
  }
}
