import { githubArgs, githubRepository } from './connector-github-identity'
import { textReaders } from './connector-text-documents'
import { languageTagOfPath } from '../../components/common/source-payload'
import { portraitSource, resultImage } from './connector-media'
import { asRecord, asString } from '../../lib/json-coerce'
import {
  collection, hasError, markdownBody, meta, operations, serviceLink, type ConnectorItem, type ConnectorPerson, type Registration, type Row, type Template,
} from './connector-model'

export function githubPerson(field: ConnectorPerson['field'], raw: unknown): ConnectorPerson | undefined {
  // MinimalPullRequest uses login strings for reviewers and assignees.
  if (typeof raw === 'string' && (field === 'reviewer' || field === 'assignee' || field === 'sender')) {
    return /^[\w-]+(?:\[bot\])?$/.test(raw) ? { field, name: raw } : undefined
  }
  const account = asRecord(raw)
  const login = asString(account?.login)
  if (!account || hasError(account) || !login || login === '[REDACTED]') return
  const avatar = portraitSource([account.avatar_url, account.avatarUrl],
    value => resultImage(value, 'avatars.githubusercontent.com'))
  const profile = serviceLink(account.profile_url ?? account.html_url ?? account.url, 'github.com')
  const href = profile && new URL(profile).pathname.replace(/\/$/, '').toLowerCase() === '/' + login.toLowerCase()
    ? profile : undefined
  const display = asString(account.name)
  const name = display && display !== '[REDACTED]' ? display : login
  return { field, name, avatar, href, handle: name === login ? undefined : login }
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

function fileLink(row: Row, title: string, input: unknown) {
  const href = serviceLink(row.display_url, 'github.com') ?? serviceLink(row.html_url, 'github.com')
  if (!href) return null
  const match = /^\/([\w.-]+\/[\w.-]+)\/blob\/[^/]+(\/.+)$/.exec(new URL(href).pathname)
  if (!match) return null
  if (!githubRepository(githubArgs(input), [row], [match[1]!])) return null
  try {
    return decodeURIComponent(match[2]!).endsWith('/' + title) ? href : null
  } catch {
    return null
  }
}

const sourceFile: Template['decode'] = (_, row, input) => {
  const title = asString(row?.display_title) ?? asString(row?.name)
  if (!row || !title || row.truncated === true || row.too_large === true || row.has_more === true
    || row.git_lfs_pointer === true || row.encoding !== 'utf-8'
    || typeof row.content !== 'string' || row.content === '[REDACTED]') return null
  const language = languageTagOfPath(title) ?? ''
  const format = language === 'md' || language === 'markdown' ? 'markdown' : 'code'
  return {
    kind: 'document', layout: 'document', title, href: fileLink(row, title, input),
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
  const person = githubPerson('sender', row.user ?? review?.user ?? row.author)
  const author = person && '@' + (person.handle ?? person.name)
  const path = asString(row.path)
  const line = typeof row.line === 'number' && Number.isSafeInteger(row.line) && row.line > 0 ? row.line : undefined
  const time = asString(row.submitted_at ?? review?.submitted_at ?? row.created_at)
  return {
    kind: 'message', title: author ?? (status ? '리뷰' : '댓글'), href: commentLink(row, envelope),
    people: person && author ? [{ ...person, name: author, handle: undefined }] : [],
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
