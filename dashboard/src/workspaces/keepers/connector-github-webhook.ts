import { asRecord, asString } from '../../lib/json-coerce'
import { commitItem, githubItem } from './connector-github'
import { githubPerson } from './connector-repository'
import { date, meta, serviceLink, type ConnectorItem, type ConnectorResult, type Row } from './connector-model'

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
    bodyFormat: 'markdown', bodyText: asString(row.body),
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
  const repository = asString(asRecord(data.repository)?.full_name)
  const args: Row = { repository_full_name: repository }
  const action = asString(data.action)
  const result = (label: string, items: ConnectorItem[]): ConnectorResult | null => items.length
    ? { service: 'github', operation: action ? `${label} · ${action}` : label, kind: 'list', items }
    : null
  const thread = (raw: unknown, field: 'issue' | 'pull_request', extra: Partial<ConnectorItem> = {}) => {
    const row = asRecord(raw)
    const item = row && githubItem(row, field, args)
    return item ? [{ ...item, ...extra }] : []
  }
  switch (event) {
    case 'pull_request':
      return result('PR', thread(data.pull_request, 'pull_request'))
    case 'issues':
      return result('이슈', thread(data.issue, 'issue'))
    case 'issue_comment': {
      const comment = asRecord(data.comment)
      return result('댓글', thread(data.issue, 'issue', {
        excerpt: asString(comment?.body),
      }))
    }
    case 'pull_request_review': {
      const review = asRecord(data.review)
      const state = asString(review?.state)
      const reviewer = githubLogin(review?.user)
      return result('PR 리뷰', thread(data.pull_request, 'pull_request', {
        excerpt: [state, reviewer && '@' + reviewer, asString(review?.body)].filter(Boolean).join(' · ') || undefined,
      }))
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
