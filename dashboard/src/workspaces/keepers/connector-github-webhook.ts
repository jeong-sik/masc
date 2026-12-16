import { asRecord, asString } from '../../lib/json-coerce'
import { commitItem, githubItem } from './connector-github'
import { githubComment, githubPerson } from './connector-repository'
import { date, markdownBody, meta, serviceLink, type ConnectorItem, type ConnectorResult, type Row } from './connector-model'

// GitHub names a delivery's event only in its X-GitHub-Event header, which
// the server keeps as github_event. The body's action says what happened
// within that event. Events without a card stay as the received JSON.

function githubLogin(raw: unknown) {
  const person = githubPerson('author', raw)
  return person && (person.handle ?? person.name)
}

// A release page must belong to the repository the delivery names.
function releaseLink(raw: unknown, repository: string | undefined) {
  const link = serviceLink(raw, 'github.com')
  if (!link || !repository) return null
  const path = new URL(link).pathname.toLowerCase()
  return path.startsWith('/' + repository.toLowerCase() + '/releases/') ? link : null
}

function release(raw: unknown, repository: string | undefined): ConnectorItem | null {
  const row = asRecord(raw)
  const tag = asString(row?.tag_name)
  if (!row || !tag) return null
  const name = asString(row.name)
  return {
    kind: 'reference', title: name && name !== tag ? `${tag} · ${name}` : tag,
    href: releaseLink(row.html_url, repository),
    metadata: meta({
      status: row.draft === true ? 'draft' : row.prerelease === true ? 'prerelease' : undefined,
      author: githubLogin(row.author), project: repository,
      updated: date(row.published_at ?? row.created_at),
    }),
    bodyFormat: 'markdown', bodyText: markdownBody(row.body),
  }
}

// A push lists its commits with id, url and timestamp; the commit card reads
// sha, html_url and author.date.
function pushedCommits(data: Row, args: Row): ConnectorItem[] {
  if (!Array.isArray(data.commits)) return []
  return data.commits.flatMap(raw => {
    const commit = asRecord(raw)
    const author = asRecord(commit?.author)
    const item = commit && commitItem({
      sha: commit.id, message: commit.message, html_url: commit.url,
      author: { name: author?.name, date: commit.timestamp },
    }, args)
    return item ? [item] : []
  })
}

function branch(ref: unknown) {
  const value = asString(ref)
  return value?.startsWith('refs/heads/') ? value.slice('refs/heads/'.length) : value
}

export function githubWebhookResult(event: string, data: Row): ConnectorResult | null {
  // Every event below names its repository. Without one, no link could be
  // checked against it, so the delivery stays as the received JSON.
  const repository = asString(asRecord(data.repository)?.full_name)
  if (!repository) return null
  const args: Row = { repository_full_name: repository }
  const action = asString(data.action)
  const result = (label: string, items: ConnectorItem[]): ConnectorResult | null => items.length
    ? { service: 'github', operation: action ? `${label} · ${action}` : label, kind: 'list', items }
    : null
  const thread = (raw: unknown, field: 'issue' | 'pull_request') => {
    const row = asRecord(raw)
    const item = row && githubItem(row, field, args)
    return item ? [item] : []
  }
  // A comment or a review is the news. Its thread comes first as a header
  // without its description, so the card reads like the thread on GitHub and
  // the thread's author is not shown as the comment's.
  const reply = (raw: unknown, field: 'issue' | 'pull_request', comment: Row | null) => {
    const parent = asRecord(raw)
    const item = parent && githubItem(parent, field, args)
    // GitHub reports PR conversations as issues. Once githubItem has
    // checked both sets of URLs, match the comment to the PR page. Its
    // issue API URL still belongs to the same repository and number.
    const thread = field === 'issue' && item?.kind === 'pull_request' && item.href
      ? { number: parent?.number, html_url: item.href } : parent
    const said = thread && comment && githubComment(comment, [thread], args)
    if (!item || !said) return []
    const { bodyFormat: _format, bodyText: _text, changes: _changes, ...header } = item
    return [header, said]
  }
  switch (event) {
    case 'pull_request':
      return result('PR', thread(data.pull_request, 'pull_request'))
    case 'issues':
      return result('이슈', thread(data.issue, 'issue'))
    case 'issue_comment':
      return result('댓글', reply(data.issue, 'issue', asRecord(data.comment)))
    case 'pull_request_review': {
      // Webhooks name a review state in lowercase; the comment card reads
      // the REST spelling.
      const review = asRecord(data.review)
      const state = asString(review?.state)
      return result('PR 리뷰', reply(data.pull_request, 'pull_request',
        review && { ...review, state: state?.toUpperCase() }))
    }
    case 'release': {
      const item = release(data.release, repository)
      return result('릴리스', item ? [item] : [])
    }
    case 'push': {
      const commits = pushedCommits(data, args)
      const name = branch(data.ref)
      return commits.length
        ? { service: 'github', operation: name ? `푸시 · ${name}` : '푸시', kind: 'list', items: commits }
        : null
    }
    case 'ping': {
      const zen = asString(data.zen)
      return result('연결 확인', [{
        kind: 'reference', title: repository ?? 'GitHub', href: null, excerpt: zen,
        metadata: meta({ event: asString(asRecord(data.hook)?.type) }),
      }])
    }
    default:
      return null
  }
}
