import { languageTagOfPath } from '../../components/common/source-payload'
import { asRecord, asString } from '../../lib/json-coerce'
import {
  collection, hasError, meta, operations, serviceLink, type ConnectorItem, type Registration, type Row, type Template,
} from './connector-model'

export function markdownBody(value: unknown) {
  // Leading spaces and trailing hard breaks have meaning in Markdown.
  return typeof value === 'string' && value.trim() && value.trim() !== '[REDACTED]' ? value : undefined
}

function repository(row: Row) {
  const base = asRecord(asRecord(row.base)?.repo)
  return asString(base?.full_name ?? row.repository_full_name ?? row.repo_full_name
    ?? asRecord(row.repository)?.full_name ?? row.repository)?.toLowerCase()
}

function discussion(row: Row) {
  const href = serviceLink(row.html_url, 'github.com') ?? serviceLink(row.display_url, 'github.com')
    ?? serviceLink(row.url, 'github.com')
  if (!href) return null
  const match = /^\/([\w.-]+\/[\w.-]+)\/(pull|issues)\/([1-9]\d*)(?:\/files)?\/?$/.exec(new URL(href).pathname)
  if (!match) return null
  return { href, repo: match[1]!.toLowerCase(), kind: match[2], number: Number(match[3]) }
}

export function githubItemLink(row: Row, kind: 'pull' | 'issues', number: number, wrapper?: Row) {
  const target = discussion(row) ?? (wrapper && discussion(wrapper))
  if (!target || target.kind !== kind || target.number !== number) return null
  for (const source of wrapper ? [row, wrapper] : [row]) {
    const repo = repository(source)
    if (repo && repo !== target.repo) return null
    if ([source.number, source.issue_number, source.pr_number].some(id => id != null && id !== number)) return null
  }
  return target.href
}

function commentLink(row: Row, envelope: Row | null) {
  const target = discussion(row)
  if (!target) return null
  if (envelope && (asString(envelope.display_url) || asString(envelope.url))) {
    const parent = discussion(envelope)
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
  if (!row || !title || row.git_lfs_pointer === true || row.encoding !== 'utf-8'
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
  const state = asString(row.state) ?? asString(review?.state)
  const status = state && reviewStates.has(state) ? state : undefined
  const body = markdownBody(row.body)
  if (!body && !status) return null
  const account = asRecord(row.user) ?? asRecord(review?.user)
  const author = !hasError(account) && asString(account?.login)
  const path = asString(row.path)
  const line = typeof row.line === 'number' && Number.isSafeInteger(row.line) && row.line > 0 ? row.line : undefined
  const time = asString(row.submitted_at ?? review?.submitted_at ?? row.created_at)
  return {
    kind: 'message', title: author ? '@' + author : status ? '리뷰' : '댓글', href: commentLink(row, envelope),
    metadata: meta({ status, path: path && path + (line ? ':' + line : '') }),
    bodyFormat: 'markdown', bodyText: body,
    timestamp: time && Number.isFinite(Date.parse(time)) ? new Date(time).toISOString() : undefined,
  }
}

export const repositoryTemplates: Registration[] = [
  ...operations('github', ['fetch_file'], '파일 보기', sourceFile),
  ...operations('github', ['fetch_pr_comments', 'fetch_issue_comments', 'list_issue_comments',
    'list_pull_request_review_comments'], '댓글', collection('comments', comment)),
]
