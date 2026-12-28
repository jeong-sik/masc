import { isSecretJsonValue } from '../../components/primitives/structured-payload'
import { asRecord, asString } from '../../lib/json-coerce'
import { parseUrl } from '../../lib/parse-url'
import { inlineRaster, portraitSource } from './connector-media'
import {
  collection, date, hasError, list, meta, nonnegativeInt, operations, recordedArgs, serviceLink, single,
  type ConnectorBody, type ConnectorComment, type ConnectorFile, type ConnectorItem, type ConnectorPerson, type Registration, type Row,
} from './connector-model'

const reads = [
  ...operations('atlassian', ['getAccessibleAtlassianResources'], 'Atlassian 사이트 목록', collection('resources', accessibleResource)),
  ...operations('atlassian', ['searchConfluenceUsingCql', 'searchConfluence'], 'Confluence 검색', pageSearch),
  ...operations('atlassian', ['getConfluencePage'], 'Confluence 페이지', pageDetail),
  ...operations('atlassian', ['getConfluenceContent'], 'Confluence 콘텐츠', pageDetail),
  ...operations('atlassian', ['searchJiraIssuesUsingJql'], 'Jira 검색', jiraSearch),
  ...operations('atlassian', ['getJiraIssue'], 'Jira 이슈', jiraDetail),
  ...operations('atlassian', ['listJiraIssueComments'], 'Jira 댓글', issueComments),
  ...operations('atlassian', ['search'], 'Rovo 검색', collection('results', reference)),
  ...operations('atlassian', ['fetch'], 'Rovo 조회', single(reference)),
]

// Only named reads from this same registry can be displayed through Rovo.
// Resolution is local to the recorded call. It never invokes a tool.
export const atlassianTemplates: Registration[] = [
  ...reads,
  ['atlassian_executeRead', { service: 'atlassian', operation: 'Rovo 조회', resolve: rovoRead, decode: () => null }],
]

export function atlassianLink(raw: unknown) {
  return serviceLink(raw, '.atlassian.net', 'www.atlassian.com')
}

// Only a literal host or URL establishes an origin for a link. A UUID
// or site prefix can identify a filter but cannot supply a URL.
export function atlassianSiteOrigin(input: Row | null) {
  const id = asString(input?.cloudId)
  if (!id) return
  const raw = /^[a-z0-9-]+\.atlassian\.net$/i.test(id) ? 'https://' + id : id
  const href = serviceLink(raw, '.atlassian.net')
  if (!href) return
  const site = new URL(href)
  if (!site.search && !site.hash && (['/', '/wiki', '/wiki/'].includes(site.pathname)
    || issueKeyFromPath(site.pathname))) return site.origin
  return undefined
}

export function atlassianSite(input: Row | null) {
  const origin = atlassianSiteOrigin(input)
  const value = origin ? new URL(origin).hostname.replace(/\.atlassian\.net$/, '') : asString(input?.cloudId)
  return value && /^[a-z0-9-]+$/i.test(value) && !isSecretJsonValue(value) ? value.toLowerCase() : undefined
}

function rovoRead(input: unknown) {
  const outer = recordedArgs(input)
  const inner = asRecord(outer?.inputs)
  if (!outer || !inner || typeof outer.name !== 'string') return
  const name = 'atlassian_' + outer.name
  if (!reads.some(([tool]) => tool === name)) return
  const site = atlassianSite(outer)
  const nested = atlassianSite(inner)
  if ((outer.cloudId !== undefined && !site) || (inner.cloudId !== undefined && !nested)
    || (!site && !nested) || (site && nested && site !== nested)) return
  const cloudId = atlassianSiteOrigin(outer) ?? atlassianSiteOrigin(inner) ?? outer.cloudId ?? inner.cloudId
  const args = atlassianArgs({ ...inner, cloudId })
  return args ? { name, args } : undefined
}

function issueKeyFromPath(path: string) {
  const key = path.match(/^\/browse\/([^/]+)\/?$/)?.[1]
  if (!key) return
  try {
    const value = decodeURIComponent(key)
    return jiraProjectKey(value) ? value : undefined
  } catch { return }
}

// A full issue URL carries both a site and a key. Never use its key to
// select another workspace, even when the same project exists there.
export function atlassianArgs(input: unknown) {
  const args = recordedArgs(input)
  const issue = asString(args?.issueIdOrKey)
  if (!args || !issue?.includes('/')) return args
  const href = serviceLink(issue, '.atlassian.net')
  if (!href) return null
  const url = new URL(href)
  const key = issueKeyFromPath(url.pathname)
  const site = atlassianSite(args)
  if (!key || (args.cloudId != null && (!site || atlassianSite({ cloudId: url.origin }) !== site))) return null
  return { ...args, issueIdOrKey: key, cloudId: url.origin }
}

// Rovo may send issue coordinates and the selected response format
// beside data. Only these named companions belong to a nested result.
export function rovoData(outer: Row, name: string) {
  if (['results', 'issues', 'id', 'key', 'content', 'comments', 'values', 'resources'].some(key => Object.hasOwn(outer, key))) return null
  const data = asRecord(outer.data)
  const companions: Row = {}
  for (const field of ['_links', 'issueKey', 'issueId', 'issue', 'appliedContentFormat']) {
    if (outer[field] == null) continue
    if (data?.[field] != null && data[field] !== outer[field]) return null
    companions[field] = outer[field]
  }
  if (name === 'atlassian_listJiraIssueComments' && Array.isArray(outer.data)) return { ...companions, comments: outer.data }
  if (!Object.keys(companions).length) return outer.data
  return data && { ...data, ...companions }
}

function documentId(value: unknown) {
  return asString(value) ?? nonnegativeInt(value)
}

function pageNumber(url: URL) {
  if (/^\/(?:wiki\/)?pages\/viewpage\.action$/.test(url.pathname)) return url.searchParams.get('pageId') ?? undefined
  return url.pathname.match(/^\/(?:wiki\/)?(?:spaces\/[^/]+\/)?pages\/(\d+)(?:\/|$)/)?.[1]
}

function pageLink(targets: unknown[], bases: unknown[], expectedId?: string): string | null {
  let root: URL | undefined
  for (const input of bases) {
    if (input == null) continue
    const site = atlassianLink(input)
    if (!site) return null
    const base = new URL(site)
    if (base.pathname.startsWith('//') || (root && root.origin !== base.origin)) return null
    root ??= base
  }
  let href: string | null = null
  let origin = root?.origin
  for (const input of targets) {
    const target = asString(input)
    if (!target) continue
    let absolute = target
    if (target.startsWith('/')) {
      if (target.startsWith('//') || target.includes('\\')) return null
      if (!root) continue
      const path = target.startsWith('/wiki/') ? target : root.pathname.replace(/\/$/, '') + target
      const url = parseUrl(path, root.href)
      if (!url) return null
      absolute = url.href
    }
    const web = atlassianLink(absolute)
    if (!web) return null
    const url = new URL(web)
    if (origin && url.origin !== origin) return null
    origin ??= url.origin
    const id = pageNumber(url)
    if (expectedId && id && expectedId !== id) return null
    expectedId ??= id
    href ??= web
  }
  return href
}

// Never resolve child URLs without a verified parent. An unlinked title
// still has a readable author and filenames, and may have local images.
function relatedLink(base: string | null, ...targets: unknown[]) {
  if (!base) return
  return pageLink(targets, [base]) ?? undefined
}

function image(value: unknown, base: string | null) {
  const source = asString(value)
  if (!source) return
  if (source.startsWith('data:')) return inlineRaster(source)
  if (!base) return
  return serviceLink(source, 'avatar-management--avatars.us-west-2.prod.public.atl-paas.net')
    ?? pageLink([source], [base]) ?? undefined
}

function identity(field: ConnectorPerson['field'], person: unknown, base: string | null): ConnectorPerson[] {
  const user = asRecord(person)
  const name = asString(user?.displayName) ?? asString(user?.publicName) ?? asString(person)
  if (!name || name === '[REDACTED]' || hasError(user)) return []
  const avatars = asRecord(user?.avatarUrls) ?? asRecord(user?.avatar_urls)
  const avatar = portraitSource([
    avatars?.['48x48'], avatars?.['32x32'], avatars?.['24x24'], avatars?.['16x16'],
    asRecord(user?.profilePicture)?.path, asRecord(user?.profilePicture)?.url, user?.avatarUrl, user?.avatar_url,
  ], value => image(value, base))
  const href = relatedLink(base, user?.webUrl, asRecord(user?._links)?.webui)
  return [{ field, name, avatar, href }]
}

function files(input: unknown, base: string | null): ConnectorFile[] {
  if (!Array.isArray(input)) return []
  return input.flatMap(raw => {
    const file = asRecord(raw)
    const name = asString(file?.filename) ?? asString(file?.title)
    if (!file || !name || hasError(file)) return []
    const links = asRecord(file._links)
    const href = relatedLink(base, file.content, links?.webui, links?.download)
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

function pageSearch(value: unknown, envelope: Row | null, input?: unknown) {
  const args = recordedArgs(input)
  return list(Array.isArray(value) ? value : envelope?.results, row => page(row, envelope, args))
}

function pageDetail(value: unknown, envelope: Row | null, input?: unknown) {
  return list([value], row => page(row, envelope, recordedArgs(input)))
}

function confluenceLink(doc: Row, row: Row, envelope: Row | null, args: Row | null) {
  const links = asRecord(doc._links)
  const parent = asRecord(row._links)
  const site = atlassianSiteOrigin(args)
  const requested = atlassianLink(args?.contentUrl)
  if (args?.contentUrl && !requested) return null
  const locator = requested ? new URL(requested) : null
  const id = documentId(doc.id)
  const located = locator ? pageNumber(locator) : undefined
  const ids = [id, located, documentId(args?.pageId), documentId(args?.contentId)].filter(Boolean)
  if (new Set(ids).size > 1) return null
  // A call URL can stand in for an absent link, never for a conflicting one.
  const targets = [links?.webui, parent?.webui, row.webUrl, row.url]
  if (doc !== row) targets.push(doc.webUrl, doc.url)
  if (id && located === id && !targets.some(value => value != null)) targets.push(requested)
  return pageLink(targets, [
    links?.base, parent?.base, asRecord(envelope?._links)?.base,
    site && site + '/wiki', locator && locator.origin + '/wiki',
  ], ids[0])
}

function page(row: Row, envelope: Row | null, args: Row | null): ConnectorItem | null {
  const doc = asRecord(row.content) ?? row
  const title = asString(doc.title) ?? asString(row.title)
  const links = asRecord(doc._links)
  const href = confluenceLink(doc, row, envelope, args)
  if (!title || !(documentId(doc.id) || asString(row.url) || asString(links?.webui) || href)) return null
  if (hasError(doc) || hasError(asRecord(doc.body))) return null
  const base = href ? new URL('/wiki', href).href : null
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
      updated: date(row.lastModified) ?? date(doc.lastModified) ?? date(version?.when) ?? date(version?.createdAt),
      version: nonnegativeInt(version?.number),
    }),
    excerpt: snippet ?? summary ?? bodyText ?? asString(doc.description),
    textLabel: snippet ? '검색 발췌' : summary ? '문서 요약' : bodyText ? '문서 본문' : '설명',
  }
}

export function jiraProjectKey(issue: unknown) {
  return typeof issue === 'string' ? issue.match(/^([\p{L}\p{N}_]+)-\d+$/u)?.[1] : undefined
}

function jiraLink(row: Row, key: string, args: Row | null): string | null {
  if (!jiraProjectKey(key)) return null
  const requested = documentId(args?.issueIdOrKey)
  const id = documentId(row.id) ?? (requested && /^\d+$/.test(requested) ? requested : undefined)
  const site = atlassianSiteOrigin(args)
  const web = atlassianLink(row.webUrl)
  const url = atlassianLink(row.url)
  // A 3LO self URL identifies the issue through the gateway. Only the
  // recorded site supplies a browser origin, and the issue ID must still agree.
  const gateway = serviceLink(row.self, 'api.atlassian.com')
  const tenant = gateway && new URL(gateway).pathname.match(/^\/ex\/jira\/([^/]+)\//)?.[1]
  const requestedSite = atlassianSite(args)
  const uuid = requestedSite && /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(requestedSite)
  if (uuid && tenant && tenant.toLowerCase() !== requestedSite) return null
  const issuePath = gateway && new URL(gateway).pathname.match(/^\/ex\/jira\/[^/]+(\/rest\/api\/[^/]+\/issue\/[^/]+)\/?$/)?.[1]
  const self = atlassianLink(row.self) ?? (site && issuePath ? site + issuePath : null)
  const root = web ?? url ?? self ?? site
  if (!root || (!web && !url && !self && (row.webUrl || row.self || row.url))) return null
  const origin = new URL(root).origin
  if (site && origin !== site) return null
  if (!site && requestedSite && !uuid && atlassianSite({ cloudId: origin }) !== requestedSite) return null
  const matches = (value: string) => /^\d+$/.test(value) ? !id || value === id : value.toUpperCase() === key.toUpperCase()
  if (requested && !matches(requested)) return null
  for (const href of [web, url, self]) {
    if (!href) continue
    const target = new URL(href)
    if (target.origin !== origin) return null
    const issue = target.pathname.match(/^\/(browse|rest\/api\/[^/]+\/issue)\/([^/]+)/)
    if (!issue?.[2]) return null
    try {
      const value = decodeURIComponent(issue[2])
      if (issue[1] === 'browse' ? value.toUpperCase() !== key.toUpperCase() : !matches(value)) return null
    } catch { return null }
  }
  return web ?? url ?? new URL('/browse/' + encodeURIComponent(key), root).href
}

// A search that asked for the key alone gets each issue's id and key and no
// fields. Only that request makes a bare key an issue.
function bareIssue(row: Row, args: Row | null): ConnectorItem | null {
  const key = asString(row.key)
  if (!key || !jiraProjectKey(key)) return null
  return { kind: 'issue', code: key, title: key, href: jiraLink(row, key, args), metadata: meta({}) }
}

function jiraSearch(value: unknown, envelope: Row | null, input?: unknown) {
  const issues = envelope?.issues
  const group = asRecord(issues)
  if (hasError(group)) return null
  const args = recordedArgs(input)
  const keysOnly = Array.isArray(args?.fields) && args.fields.length > 0 && args.fields.every(field => field === 'key')
  return list(Array.isArray(value) ? value : group?.nodes ?? issues,
    row => keysOnly && row.fields === undefined ? bareIssue(row, args) : issue(row, envelope, args))
}

// The structured Rovo projection also wraps a single issue in issues.nodes.
function jiraDetail(value: unknown, envelope: Row | null, input?: unknown) {
  if (!envelope?.issues) return list([value], row => issue(row, envelope, recordedArgs(input)))
  if (envelope.key || envelope.fields) return null
  const group = jiraSearch(value, envelope, input)
  return group?.items.length === 1 ? group : null
}

// The comment count may cover a longer thread than the returned page.
// Never reconstruct a missing reply or look up a user by account ID.
function comment(raw: unknown, base: string | null, format: unknown): ConnectorComment | undefined {
  const item = asRecord(raw)
  if (!item || hasError(item)) return
  const body = richBody(item.body, item.appliedContentFormat ?? format)
  if (!body) return
  const created = asString(item.created)
  const restrictions: string[] = []
  if (item.jsdPublic === false) restrictions.push('내부 메모')
  if (item.visibility != null) {
    const group = asString(asRecord(item.visibility)?.value)
    restrictions.push(group ? group + ' 공개' : '공개 범위 제한')
  }
  return { body, author: identity('author', item.author, base)[0], restrictions,
    id: documentId(item.id), parentId: documentId(item.parentId),
    created: created && Number.isFinite(Date.parse(created)) ? created : undefined }
}

function jiraComments(section: Row | null, base: string | null, format: unknown): ConnectorComment[] {
  if (hasError(section) || !Array.isArray(section?.comments)) return []
  return section.comments.flatMap(raw => comment(raw, base, format) ?? [])
}

function issueComments(value: unknown, envelope: Row | null, input?: unknown) {
  if (envelope?.comments != null && envelope.values != null) return null
  const args = recordedArgs(input)
  const requested = documentId(args?.issueIdOrKey)
  const issue = asRecord(envelope?.issue)
  if (hasError(issue) || (issue?.key && envelope?.issueKey && issue.key !== envelope.issueKey)
    || (issue?.id && envelope?.issueId && issue.id !== envelope.issueId)) return null
  const key = asString(envelope?.issueKey ?? issue?.key) ?? (jiraProjectKey(requested) ? requested : undefined)
  const parent = key && jiraProjectKey(key) ? key : undefined
  const href = parent ? jiraLink({ ...issue, id: envelope?.issueId ?? issue?.id }, parent, args) : null
  const origin = href ? new URL(href).origin : null
  const entries = envelope?.comments ?? envelope?.values ?? value
  const seen = new Set<string>()
  const result = list(entries, row => {
    const item = comment(row, origin, envelope?.appliedContentFormat ?? args?.responseContentFormat)
    if (!item || (item.id && (seen.has(item.id) || item.id === item.parentId))) return null
    if (item.id) seen.add(item.id)
    const author = item.author?.name
    const scope = item.restrictions?.join(' · ')
    const title = parent ?? 'Jira 댓글'
    return { kind: 'reference', title, href, comment: item, people: item.author ? [item.author] : [], metadata: meta({
      author, updated: date(item.created), access: scope, type: item.parentId ? '답글' : '댓글',
    }) }
  })
  if (!result) return null
  // Group only children whose root is on this page. Keep every item in
  // the list for counts and table views, including replies from other pages.
  const groups = new Map<string, ConnectorItem[]>()
  const roots: ConnectorItem[][] = []
  for (const item of result.items) {
    const key = item.comment?.parentId ?? item.comment?.id
    if (!key) { roots.push([item]); continue }
    let group = groups.get(key)
    if (!group) { group = []; groups.set(key, group); roots.push(group) }
    if (item.comment?.parentId) group.push(item)
    else group.unshift(item)
  }
  return { ...result, items: roots.flat(), emptyLabel: '댓글이 없습니다.' }
}

function jiraStatusCategory(status: Row | null): string | undefined {
  const category = asRecord(status?.statusCategory)
  const key = asString(category?.key)?.toLowerCase()
  if (key === 'done' || key === 'indeterminate' || key === 'new') return key
  const name = asString(category?.name)?.toLowerCase()
  if (name === 'done') return 'done'
  if (name === 'in progress') return 'indeterminate'
  if (name === 'to do') return 'new'
  return key
}

function issue(row: Row, envelope: Row | null, args: Row | null): ConnectorItem | null {
  const fields = asRecord(row.fields) ?? row
  if (hasError(fields)) return null
  const key = asString(row.key)
  const summary = asString(fields.summary)
  // A search may ask for a few fields such as status and duedate only. The
  // row still names an issue when Jira returns its `fields` object; without
  // one, an object with a bare key and no summary is not read as an issue.
  if (!key || (!summary && !asRecord(row.fields))) return null
  const href = jiraLink(row, key, args)
  const base = href ? new URL(href).origin : null
  const people = [...identity('assignee', fields.assignee, base), ...identity('reporter', fields.reporter, base)]
  const status = asRecord(fields.status)
  const media = files(fields.attachment, base)
  const format = row.appliedContentFormat ?? envelope?.appliedContentFormat ?? args?.responseContentFormat
  const body = richBody(fields.description, format)
  const comments = jiraComments(asRecord(fields.comment), base, format)
  return {
    kind: 'issue', code: key, title: summary ? key + ' · ' + summary : key, href, people, files: media, body, comments,
    tags: labels(fields.labels),
    statusCategory: jiraStatusCategory(status),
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
  const people = identity('author', metadata?.author, new URL(href).origin)
  return {
    kind: 'reference', title, href, people,
    metadata: meta({ type: row.type, author: people[0]?.name, updated: date(metadata?.updatedAt) }),
    excerpt: asString(row.text) ?? asString(row.excerpt),
  }
}

function resourceProducts(raw: unknown): { readonly tags: string[]; readonly access?: string } {
  if (!Array.isArray(raw)) return { tags: [] }
  const seen = new Set<string>()
  const tags: string[] = []
  let readWrite = 0
  let readOnly = 0
  for (const entry of raw) {
    const product = asRecord(entry)
    if (!product || hasError(product)) continue
    const id = asString(product.id) ?? asString(product.name)
    if (!id || id === '[REDACTED]' || isSecretJsonValue(id)) continue
    const access = asString(product.access)
    if (access === 'read-write') readWrite++
    else if (access === 'read-only') readOnly++
    const label = access === 'read-only' ? `${id} (읽기 전용)` : id
    if (seen.has(label)) continue
    seen.add(label)
    tags.push(label)
  }
  const parts: string[] = []
  if (readWrite > 0) parts.push(`읽기·쓰기 ${readWrite}`)
  if (readOnly > 0) parts.push(`읽기 전용 ${readOnly}`)
  return { tags, access: parts.length ? parts.join(' · ') : undefined }
}

function accessibleResource(row: Row): ConnectorItem | null {
  const href = atlassianLink(row.url)
  if (!href) return null
  const name = asString(row.name)
  const title = (name && name !== '[REDACTED]' && !isSecretJsonValue(name) ? name : undefined)
    ?? new URL(href).hostname
  const { tags, access } = resourceProducts(row.products)
  const scopes = Array.isArray(row.scopes)
    ? row.scopes.filter(scope => typeof scope === 'string' && scope.trim()
      && scope !== '[REDACTED]' && !isSecretJsonValue(scope)).length
    : 0
  return {
    kind: 'reference',
    title,
    href,
    tags,
    metadata: meta({
      type: '사이트',
      access: access ?? (scopes > 0 ? `권한 ${scopes}개` : undefined),
      count: tags.length > 0 ? String(tags.length) : undefined,
    }),
  }
}
