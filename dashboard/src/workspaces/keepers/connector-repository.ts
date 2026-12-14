import { languageTagOfPath } from '../../components/common/source-payload'
import { asRecord, asString } from '../../lib/json-coerce'
import {
  collection, hasError, operations, serviceLink, type ConnectorItem, type Registration, type Row, type Template,
} from './connector-model'

function githubLink(value: unknown) {
  return serviceLink(value, 'github.com')
}

const sourceFile: Template['decode'] = (_, row) => {
  const title = asString(row?.display_title) ?? asString(row?.name)
  if (!row || !title || row.git_lfs_pointer === true || row.encoding !== 'utf-8'
    || typeof row.content !== 'string' || row.content === '[REDACTED]') return null
  const language = languageTagOfPath(title) ?? ''
  const format = language === 'md' || language === 'markdown' ? 'markdown' : 'code'
  return {
    kind: 'document', layout: 'document', title, href: githubLink(row.display_url ?? row.html_url),
    pages: [{ title, text: row.content, format, language }],
  }
}

function comment(row: Row): ConnectorItem | null {
  const body = asString(row.body)
  if (!body || body === '[REDACTED]') return null
  const account = asRecord(row.user)
  const author = !hasError(account) && asString(account?.login)
  const path = asString(row.path)
  const line = typeof row.line === 'number' && Number.isSafeInteger(row.line) && row.line > 0 ? row.line : undefined
  const time = asString(row.created_at)
  const href = githubLink(row.html_url) ?? githubLink(row.url)
  return {
    kind: 'message', title: author ? '@' + author : '댓글', href,
    metadata: path ? { path: path + (line ? ':' + line : '') } : {},
    bodyFormat: 'markdown', bodyText: body,
    timestamp: time && Number.isFinite(Date.parse(time)) ? new Date(time).toISOString() : undefined,
  }
}

export const repositoryTemplates: Registration[] = [
  ...operations('github', ['fetch_file'], '파일 보기', sourceFile),
  ...operations('github', ['fetch_pr_comments', 'fetch_issue_comments', 'list_issue_comments',
    'list_pull_request_review_comments'], '댓글', collection('comments', comment)),
]
