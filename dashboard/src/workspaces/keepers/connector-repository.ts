import { githubRepository, githubCommentLink } from './connector-github-identity'
import { textReaders } from './connector-text-documents'
import { languageTagOfPath } from '../../components/common/source-payload'
import { portraitSource, resultImage } from './connector-media'
import { asRecord, asString } from '../../lib/json-coerce'
import {
  list, hasError, markdownBody, meta, operations, recordedArgs, serviceLink, type ConnectorItem, type ConnectorPerson, type Registration, type Row, type Template,
} from './connector-model'

const loginPattern = /^[\w-]+(?:\[bot\])?$/

export function githubPerson(field: ConnectorPerson['field'], raw: unknown): ConnectorPerson | undefined {
  // MinimalPullRequest uses login strings for reviewers and assignees.
  if (typeof raw === 'string' && (field === 'reviewer' || field === 'assignee' || field === 'sender')) {
    return loginPattern.test(raw) ? { field, name: raw } : undefined
  }
  const account = asRecord(raw)
  const login = asString(account?.login)
  if (!account || hasError(account) || !login || !loginPattern.test(login)) return
  const avatar = portraitSource([account.avatar_url, account.avatarUrl],
    value => resultImage(value, 'avatars.githubusercontent.com'))
  const profile = serviceLink(account.profile_url ?? account.html_url ?? account.url, 'github.com')
  const href = profile && new URL(profile).pathname.replace(/\/$/, '').toLowerCase() === '/' + login.toLowerCase()
    ? profile : undefined
  const display = asString(account.name)
  const name = display && display !== '[REDACTED]' ? display : login
  return { field, name, avatar, href, handle: name === login ? undefined : login }
}

function fileLink(row: Row, title: string, input: unknown) {
  const args = recordedArgs(input)
  let href: string | null = null
  for (const value of [row.display_url, row.html_url]) {
    if (!asString(value)) continue
    const url = serviceLink(value, 'github.com')
    if (!url) return null
    const match = /^\/([\w.-]+\/[\w.-]+)\/blob\/[^/]+(\/.+)$/.exec(new URL(url).pathname)
    if (!match || !githubRepository(args, [row], [match[1]!])) return null
    if (href && new URL(href).pathname !== new URL(url).pathname) return null
    try {
      const path = decodeURIComponent(match[2]!)
      if (!path.endsWith('/' + title) || (args?.path != null && (typeof args.path !== 'string'
        || !path.endsWith('/' + args.path)))) return null
    } catch { return null }
    href ??= url
  }
  return href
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

export function githubComment(row: Row, parents: readonly Row[], args: Row | null): ConnectorItem | null {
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
    kind: 'message', title: author ?? (status ? '리뷰' : '댓글'), href: githubCommentLink(row, parents, args),
    people: person && author ? [{ ...person, name: author, handle: undefined }] : [],
    metadata: meta({ status, path: path && path + (line ? ':' + line : '') }),
    bodyFormat: 'markdown', bodyText: body, excerpt,
    timestamp: time && Number.isFinite(Date.parse(time)) ? new Date(time).toISOString() : undefined,
  }
}

export const githubComments: Template['decode'] = (value, row, input) => {
  const args = recordedArgs(input)
  return list(row?.comments ?? value, item => githubComment(item, row ? [row] : [], args))
}

export const repositoryTemplates: Registration[] = [
  ...textReaders('github', ['fetch_file', 'get_file_contents'], '파일 보기', sourceFile),
  ...operations('github', ['fetch_pr_comments', 'fetch_issue_comments', 'list_issue_comments',
    'list_pull_request_review_comments'], '댓글', githubComments),
]
