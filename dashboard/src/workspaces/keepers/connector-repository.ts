import { textReaders } from './connector-text-documents'
import { languageTagOfPath } from '../../components/common/source-payload'
import { portraitSource, resultImage } from './connector-media'
import { asRecord, asString } from '../../lib/json-coerce'
import {
  collection, hasError, markdownBody, meta, operations, serviceLink, type ConnectorItem, type ConnectorPerson, type Registration, type Row, type Template,
} from './connector-model'

export function githubPerson(field: ConnectorPerson['field'], raw: unknown): ConnectorPerson | undefined {
  const account = asRecord(raw)
  const login = asString(account?.login)
  if (!account || hasError(account) || !login || login === '[REDACTED]') return
  const avatar = portraitSource([account.avatar_url, account.avatarUrl],
    value => resultImage(value, 'avatars.githubusercontent.com'))
  const href = serviceLink(account.html_url ?? account.url, 'github.com') ?? undefined
  const display = asString(account.name)
  const name = display && display !== '[REDACTED]' ? display : login
  return { field, name, avatar, href, handle: name === login ? undefined : login }
}

function repository(row: Row) {
  const base = asRecord(asRecord(row.base)?.repo)
  return asString(base?.full_name ?? row.repository_full_name ?? row.repo_full_name
    ?? asRecord(row.repository)?.full_name ?? row.repository)?.toLowerCase()
}

function discussion(raw: unknown) {
  const url = serviceLink(raw, 'github.com', 'api.github.com')
  if (!url) return null
  const { hostname, pathname } = new URL(url)
  const api = hostname === 'api.github.com'
  const match = api
    ? /^\/repos\/([\w.-]+\/[\w.-]+)\/(pulls|issues)\/([1-9]\d*)(?:\/(?:comments|reviews))?\/?$/.exec(pathname)
    : /^\/([\w.-]+\/[\w.-]+)\/(pull|issues)\/([1-9]\d*)(?:\/files)?\/?$/.exec(pathname)
  if (!match) return null
  const kind = match[2] === 'pulls' ? 'pull' : match[2]
  return { href: api ? null : url, repo: match[1]!.toLowerCase(), kind, number: match[3] }
}

function commentLink(row: Row, envelope: Row | null) {
  const target = discussion(asString(row.html_url) ?? asString(row.display_url) ?? row.url)
  if (!target?.href) return null
  for (const raw of [envelope?.html_url, envelope?.display_url, envelope?.url]) {
    if (!asString(raw)) continue
    const parent = discussion(raw)
    if (!parent || parent.repo !== target.repo || parent.number !== target.number || parent.kind !== target.kind) return null
  }
  return target.href
}

function fileLink(row: Row, title: string) {
  const href = serviceLink(row.display_url, 'github.com') ?? serviceLink(row.html_url, 'github.com')
  if (!href) return null
  const match = /^\/([\w.-]+\/[\w.-]+)\/blob\/[^/]+(\/.+)$/.exec(new URL(href).pathname)
  if (!match) return null
  const repo = repository(row)
  if (repo && repo !== match[1]!.toLowerCase()) return null
  try {
    return decodeURIComponent(match[2]!).endsWith('/' + title) ? href : null
  } catch {
    return null
  }
}

const sourceFile: Template['decode'] = (_, row) => {
  const title = asString(row?.display_title) ?? asString(row?.name)
  if (!row || !title || row.truncated === true || row.too_large === true || row.has_more === true
    || row.git_lfs_pointer === true || row.encoding !== 'utf-8'
    || typeof row.content !== 'string' || row.content === '[REDACTED]') return null
  const language = languageTagOfPath(title) ?? ''
  const format = language === 'md' || language === 'markdown' ? 'markdown' : 'code'
  return {
    kind: 'document', layout: 'document', title, href: fileLink(row, title),
    pages: [{ title, text: row.content, format, language }],
  }
}

const reviewStates = new Set(['APPROVED', 'CHANGES_REQUESTED', 'COMMENTED', 'DISMISSED', 'PENDING'])

function comment(row: Row, envelope: Row | null): ConnectorItem | null {
  const review = asRecord(row.review)
  if (hasError(review)) return null
  const status = [asString(row.state), asString(review?.state)].find(state => state && reviewStates.has(state))
  const body = markdownBody(row.body)
  if (!status && typeof row.body !== 'string' && row.body !== null) return null
  const excerpt = body || status ? undefined : asString(row.body) === '[REDACTED]' ? '본문 가림' : '본문 없음'
  const account = asRecord(row.user) ?? asRecord(review?.user)
  const login = asString(account?.login)
  const author = !hasError(account) && login !== '[REDACTED]' ? login : undefined
  const avatar = author && account ? portraitSource([account.avatar_url, account.avatarUrl],
    raw => resultImage(raw, 'avatars.githubusercontent.com')) : undefined
  const path = asString(row.path)
  const line = typeof row.line === 'number' && Number.isSafeInteger(row.line) && row.line > 0 ? row.line : undefined
  const time = asString(row.submitted_at ?? review?.submitted_at ?? row.created_at)
  return {
    kind: 'message', title: author ? '@' + author : status ? '리뷰' : '댓글', href: commentLink(row, envelope),
    people: author ? [{ field: 'sender', name: '@' + author, avatar }] : [],
    metadata: meta({ status, path: path && path + (line ? ':' + line : '') }),
    bodyFormat: 'markdown', bodyText: body, excerpt,
    timestamp: time && Number.isFinite(Date.parse(time)) ? new Date(time).toISOString() : undefined,
  }
}

export const repositoryTemplates: Registration[] = [
  ...textReaders('github', ['fetch_file'], '파일 보기', sourceFile),
  ...operations('github', ['fetch_pr_comments', 'fetch_issue_comments', 'list_issue_comments',
    'list_pull_request_review_comments'], '댓글', collection('comments', comment)),
]
