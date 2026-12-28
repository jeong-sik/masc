import { pageInfo } from './connector-pagination'
import { asRecord, asString } from '../../lib/json-coerce'
import { githubDiff, recordedChanges } from './connector-changes'
import { githubDiscussion, githubRepository } from './connector-github-identity'
import { githubComment, githubComments, githubPerson } from './connector-repository'
import {
  date,
  hasError,
  list,
  markdownBody,
  meta,
  nonnegativeInt,
  operations,
  recordedArgs,
  serviceLink,
  type ConnectorItem,
  type ConnectorPerson,
  type Registration,
  type Row,
  type Template,
} from './connector-model'
import { isCount } from '../../lib/type-guards'

function githubPeople(field: 'reviewer' | 'assignee', entries: unknown) {
  if (!Array.isArray(entries)) return []
  return entries.flatMap(entry => githubPerson(field, entry) ?? [])
}

// Cards and table cells use bylines. Chart groups use the recorded logins,
// including when a person changed their display name between results.
function githubLogin(person: ConnectorPerson) {
  return (person.handle ?? person.name).toLowerCase()
}

function githubLogins(people: ConnectorPerson[]) {
  return [...new Set(people.map(githubLogin))].sort().join(', ')
}

function githubNumber(value: unknown): value is number {
  return typeof value === 'number' && Number.isSafeInteger(value) && value > 0
}

export function githubItem(row: Row, field: 'issue' | 'pull_request', args: Row | null, wrapper: Row = {},
  collection?: Row | null): ConnectorItem | null {
  const kind = asRecord(row.pull_request) ? 'pull_request' : field
  const displayTitle = asString(row.display_title) ?? asString(wrapper.display_title)
  const title = asString(row.title) ?? asString(wrapper.title) ?? displayTitle
  const number = row.number ?? row.issue_number ?? row.pr_number
    ?? wrapper.number ?? wrapper.issue_number ?? wrapper.pr_number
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
  const target = githubDiscussion(row, wrapper, args, field, number, collection)
  const href = target?.href ?? null
  const code = '#' + number
  return {
    kind, code, title: code + ' · ' + title,
    href, tags,
    people: [...(author ? [author] : []), ...reviewers, ...assignees],
    metadata: meta({
      status, author: author && githubLogin(author), project: target?.project,
      reviewer: githubLogins(reviewers), assignee: githubLogins(assignees),
      updated: date(row.updated_at ?? row.updatedAt), labels: tags.join(', '),
      comments: nonnegativeInt(row.comments), files: nonnegativeInt(row.changed_files),
      head: ref(row.head), base: ref(row.base),
      added: added && '+' + added, deleted: deleted && '−' + deleted,
    }),
    bodyFormat: 'markdown', bodyText: markdownBody(row.body),
    changes: pull ? recordedChanges({
      diff: row.diff ?? wrapper.diff, files: row.files ?? wrapper.files,
      changed_files: row.changed_files ?? wrapper.changed_files,
      display_title: displayTitle, display_url: href,
      truncated: row.truncated === true || wrapper.truncated === true,
      too_large: row.too_large === true || wrapper.too_large === true,
      has_more: row.has_more === true || wrapper.has_more === true,
    }) ?? undefined : undefined,
  }
}

function githubList(field: 'pull_request' | 'issue', nested?: string): Template['decode'] {
  return (value, row, input) => {
    const args = recordedArgs(input)
    if (row?.items != null && row.issues != null) return null
    const items = nested ? row?.[nested] ?? value : row?.items ?? row?.issues ?? value
    const context = nested === 'sub_issues' && args ? { ...args, issue_number: undefined } : args
    return list(items, item => githubItem(item, field, context, {}, nested ? null : row))
  }
}

function githubFetch(field: 'issue' | 'pull_request'): Template['decode'] {
  return (_, wrapper, input) => !wrapper ? null : list([wrapper[field]],
    row => githubItem(row, field, recordedArgs(input), wrapper))
}

const pull: Template['decode'] = (value, row, input) => {
  if (Array.isArray(value)) return recordedChanges({ files: value }, input)
  if (!row) return null
  const number = row.number ?? row.issue_number ?? row.pr_number
  if (number == null) return recordedChanges(row, input)
  if (!githubNumber(number)) return null
  const args = recordedArgs(input)
  if (asString(row.title) || asString(row.display_title)) {
    return list([row], item => githubItem(item, 'pull_request', args))
  }
  const changes = recordedChanges(row, input)
  const target = githubDiscussion(row, {}, args, 'pull_request', number)
  return changes && { ...changes, title: '#' + number, href: target?.href ?? undefined }
}

const issue: Template['decode'] = (value, row, input) => {
  if (!row) return null
  if (Object.hasOwn(row, 'issue') && (row.title != null || row.number != null)) return null
  return list([Object.hasOwn(row, 'issue') ? row.issue : value],
    item => githubItem(item, 'issue', recordedArgs(input), item === row ? {} : row))
}

const issueParent: Template['decode'] = (_, row) => {
  if (!row || !Object.hasOwn(row, 'parent')) return null
  if (row.parent === null) return { kind: 'list', items: [], emptyLabel: '상위 이슈가 없습니다.' }
  // This reference names the parent, not the requested child.
  return list([row.parent], item => githubItem(item, 'issue', null))
}

const labels: Template['decode'] = (_, row) => list(row?.labels, label => {
  const title = asString(label.name)
  return title ? { title, kind: 'reference', href: null, metadata: {}, excerpt: asString(label.description) } : null
})

export function commitItem(row: Row, args: Row | null): ConnectorItem | null {
  const sha = asString(row.sha)
  const message = asString(row.message)
  if (!sha || !/^(?:[a-f\d]{40}|[a-f\d]{64})$/i.test(sha) || !message) return null
  const link = serviceLink(row.html_url, 'github.com')
  const path = link && /^\/([\w.-]+\/[\w.-]+)\/commit\/([a-f\d]+)\/?$/i.exec(new URL(link).pathname)
  const href = path && path[2] === sha && githubRepository(args, [row], [path[1]!]) ? link : null
  const author = asRecord(row.author)
  const [title, ...body] = message.split('\n')
  return { kind: 'reference', title: title!, href, bodyText: body.join('\n').trim() || undefined,
    metadata: meta({ commit: sha, author: author?.name, updated: date(author?.date) }) }
}

const commits: Template['decode'] = (value, _, input) => {
  const args = recordedArgs(input)
  return list(value, row => commitItem(row, args))
}

const threads: Template['decode'] = (_, row, input) => {
  const args = recordedArgs(input)
  if (!row) return null
  return list(row.review_threads, thread => {
    const comments = list(thread.comments, item => githubComment(item, [row, thread], args))
    const [first, ...replies] = comments?.items ?? []
    if (!first || typeof thread.is_resolved !== 'boolean') return null
    const count = thread.total_count
    const total = isCount(count) && count > replies.length + 1 ? count : undefined
    const status = thread.is_resolved ? '해결' : '미해결'
    return { ...first, replies, metadata: { ...first.metadata,
      status: thread.is_outdated === true ? status + ' · 이전 코드' : status,
      comments: total ? (replies.length + 1) + ' / ' + total : String(replies.length + 1) } }
  })
}

const status: Template['decode'] = (_, row) => {
  const state = asString(row?.state)
  if (!state || !Array.isArray(row?.statuses)) return null
  const steps = []
  for (const raw of row.statuses) {
    const item = asRecord(raw)
    const name = asString(item?.context)
    const status = asString(item?.state)
    if (!name || !status || hasError(item)) return null
    steps.push({ name, status, number: String(steps.length + 1) })
  }
  return { kind: 'list', items: [{
    kind: 'test', title: '커밋 상태', steps, href: null,
    metadata: meta({ status: state, commit: row.sha, count: nonnegativeInt(row.total_count) }),
  }] }
}

const checks: Template['decode'] = (_, row, input) => {
  const args = recordedArgs(input)
  if (!row) return null
  return list(row.check_runs, check => {
    const title = asString(check.name)
    const status = asString(check.conclusion) ?? asString(check.status)
    if (!title || !status || !githubNumber(check.id)) return null
    const link = serviceLink(check.html_url, 'github.com')
    const match = link && /^\/([\w.-]+\/[\w.-]+)\/(?:actions\/runs\/\d+\/job|runs)\/(\d+)\/?$/.exec(new URL(link).pathname)
    const href = match && match[2] === String(check.id) && githubRepository(args, [row, check], [match[1]!]) ? link : null
    return { title, kind: 'test', href, metadata: meta({
      status, start: check.started_at, end: check.completed_at,
    }) }
  })
}

const reviews: Template['decode'] = (value, _, input) => {
  const args = recordedArgs(input)
  return list(value, row => githubComment(row, [], args))
}

const pullDetails: Template['decode'] = (_, row, input) => row && row.diff == null && row.files == null
  ? list([row], item => githubItem(item, 'pull_request', recordedArgs(input))) : null

const pullFiles: Template['decode'] = (value, row, input) => {
  const files = row?.files ?? value
  if (!Array.isArray(files) || row?.diff != null) return null
  if (!files.length) return { kind: 'list', items: [] }
  const changes = recordedChanges(row ?? { files }, input)
  const page = pageInfo('github', row, files.length, input)
  return changes && page ? { ...changes, page, incomplete: true } : changes
}

export const githubTemplates: Registration[] = [
  ...operations('github', ['search_issues'], '이슈 검색', githubList('issue')),
  ...operations('github', ['list_issues'], '이슈 목록', githubList('issue')),
  ...operations('github', ['fetch_issue'], '이슈 조회', githubFetch('issue')),
  ...operations('github', ['search_pull_requests', 'search_prs'], 'PR 검색', githubList('pull_request')),
  ...operations('github', ['list_pull_requests'], 'PR 목록', githubList('pull_request')),
  ...operations('github', ['get_pr_info'], 'PR 조회', pull),
  ...operations('github', ['fetch_pr'], 'PR 조회', githubFetch('pull_request')),
  ['github_issue_read', { service: 'github', operation: '이슈 조회', decode: issue, methods: new Map([
    ['get', { operation: '이슈 상세', decode: issue }],
    ['get_comments', { operation: '이슈 댓글', decode: githubComments }],
    ['get_sub_issues', { operation: '하위 이슈', decode: githubList('issue', 'sub_issues') }],
    ['get_parent', { operation: '상위 이슈', decode: issueParent }],
    ['get_labels', { operation: '이슈 라벨', decode: labels }],
  ]) }],
  ['github_pull_request_read', { service: 'github', operation: 'PR 조회', decode: pull, diff: true, methods: new Map([
    ['get', { operation: 'PR 상세', decode: pullDetails }],
    ['get_diff', { operation: 'PR 코드 변경', decode: githubDiff, diff: true }],
    ['get_files', { operation: 'PR 변경 파일', decode: pullFiles }],
    ['get_status', { operation: 'PR 커밋 상태', decode: status }],
    ['get_commits', { operation: 'PR 커밋', decode: commits }],
    ['get_review_comments', { operation: 'PR 코드 리뷰', decode: threads }],
    ['get_reviews', { operation: 'PR 리뷰', decode: reviews }],
    ['get_comments', { operation: 'PR 댓글', decode: githubComments }],
    ['get_check_runs', { operation: 'PR 검사', decode: checks }],
  ]) }],
]
