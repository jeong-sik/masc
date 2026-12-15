import { isSecretJsonValue } from '../../components/primitives/structured-payload'
import { asRecord, asString } from '../../lib/json-coerce'
import { recordedArgs, serviceLink, type Row } from './connector-model'

function component(value: unknown): value is string {
  return typeof value === 'string' && /^[\w.-]+$/.test(value) && value !== '.' && value !== '..'
    && !isSecretJsonValue(value)
}

export function githubSlug(value: unknown): string | null {
  if (typeof value !== 'string') return null
  const parts = value.split('/')
  return parts.length === 2 && parts.every(component) && !isSecretJsonValue(value) ? value.toLowerCase() : null
}

function urlSlug(raw: unknown) {
  const url = serviceLink(raw, 'github.com', 'api.github.com')
  return url?.match(/^https:\/\/(?:github\.com|api\.github\.com\/repos)\/([\w.-]+\/[\w.-]+)(?:[/?#]|$)/)?.[1] ?? null
}

// A selector list is a set of alternatives. Independent selectors and a
// returned row must agree. Only a single surviving name identifies a project.
export function githubRepository(args: Row | null, results: readonly Row[] = [], links: readonly string[] = []): string | null {
  const groups: string[][] = []
  function add(raw: unknown, parse: (v: unknown) => string | null, multiple = false) {
    if (raw == null) return true
    const entries = multiple && Array.isArray(raw) ? raw : [raw]
    if (!entries.length) return true
    const names: string[] = []
    for (const item of entries) {
      const name = parse(item)
      if (!name) return false
      names.push(name)
    }
    groups.push(names)
    return true
  }
  const fromUrl = (v: unknown) => githubSlug(urlSlug(v))
  if (args) {
    const name = args.repo ?? args.repo_name
    if (args.owner != null || name != null) {
      if (!component(args.owner) || !component(name)) return null
      groups.push([(args.owner + '/' + name).toLowerCase()])
      if (args.repo_name != null && (!component(args.repo_name)
        || args.repo_name.toLowerCase() !== name.toLowerCase())) return null
    }
    const searchName = (value: unknown) => component(value) && component(args.org)
      ? githubSlug(args.org + '/' + value) : githubSlug(value)
    if (!add(args.repository_name, searchName, true)
      || !add(args.repository_full_name, githubSlug, true)
      || !add(args.repo_full_name, githubSlug)
      || !add(args.repository_url, fromUrl, true)) return null
  }
  const ids = Array.isArray(args?.repository_id) ? args.repository_id
    : args?.repository_id == null ? [] : [args.repository_id]
  for (const row of results) {
    const base = asRecord(asRecord(row.base)?.repo)
    const repo = asRecord(row.repository)
    if (!add(base?.full_name, githubSlug)
      || !add(typeof row.repository === 'string' ? row.repository : repo?.full_name, githubSlug)
      || !add(row.repository_full_name, githubSlug) || !add(row.repo_full_name, githubSlug)
      || !add(row.repository_url, fromUrl)) return null
    if (ids.length && [base?.id, repo?.id, row.repository_id].some(id => id != null && !ids.includes(id))) return null
  }
  for (const name of links) if (!add(name, githubSlug)) return null
  const [first, ...others] = groups
  if (!first) return null
  const names = new Set(first)
  for (const matches of others) {
    const allowed = new Set(matches)
    for (const name of names) if (!allowed.has(name)) names.delete(name)
  }
  return names.size === 1 ? names.values().next().value ?? null : null
}

type ThreadKind = 'issue' | 'pull_request'
function discussion(raw: unknown) {
  const url = serviceLink(raw, 'github.com', 'api.github.com')
  if (!url) return null
  const { hostname, pathname } = new URL(url)
  const api = hostname === 'api.github.com'
  const match = api
    ? /^\/repos\/([\w.-]+\/[\w.-]+)\/(pulls|issues)\/([1-9]\d*)(?:\/(comments|reviews|files))?\/?$/.exec(pathname)
    : /^\/([\w.-]+\/[\w.-]+)\/(pull|issues)\/([1-9]\d*)(?:\/(files))?\/?$/.exec(pathname)
  if (!match || (match[4] === 'files' && match[2] === 'issues')) return null
  const kind: ThreadKind = match[2] === 'issues' ? 'issue' : 'pull_request'
  return { href: api ? null : url, files: match[4] === 'files', repo: match[1]!, kind, number: match[3]! }
}

function sameNumber(value: unknown, number: string) {
  return value == null || value === number || (Number.isSafeInteger(value) && String(value) === number)
}

function pullNumbers(row: Row | null) {
  return [row?.pr_number, row?.pullNumber, row?.pull_number]
}

function matchesThread(row: Row | null, kind: ThreadKind, number: string) {
  const pulls = pullNumbers(row)
  return (kind === 'pull_request' || pulls.every(value => value == null))
    && [row?.number, row?.issue_number, ...pulls].every(value => sameNumber(value, number))
}

function htmlRelation(row: Row) {
  return asRecord(asRecord(row._links)?.html)?.href
}

function browserLinks(row: Row) {
  return [row.html_url, row.display_url, htmlRelation(row)]
}

function discussionLinks(row: Row) {
  return [...browserLinks(row), row.url]
}

export function githubDiscussion(row: Row, wrapper: Row, args: Row | null, kind: ThreadKind, number: number,
  collection?: Row | null) {
  const repos: string[] = []
  let href: string | null = null
  // An issue search can return a PR under pull_request. Its outer issue
  // URLs corroborate the coordinates, but only a recorded PR URL opens it.
  const pull = asRecord(row.pull_request)
  if (row.pull_request != null && !pull) return null
  const expected = pull ? 'pull_request' : kind
  const sources = pull ? [row, wrapper, pull] : [row, wrapper]
  if (![args, ...sources].every(source => matchesThread(source, expected, String(number)))) return null
  for (const source of sources) {
    for (const link of discussionLinks(source)) {
      if (!asString(link)) continue
      const target = discussion(link)
      if (!target || target.number !== String(number)) return null
      repos.push(target.repo)
      if (target.kind === expected) {
        // A changes response may record both the PR page and its Files tab.
        if (target.href && (!href || (target.files && link === row.display_url))) href = target.href
      } else if (!pull || source === pull) return null
    }
  }
  const project = githubRepository(args, collection ? [...sources, collection] : sources, repos)
  return project ? { project, href } : null
}

export function githubCommentLink(row: Row, parents: readonly Row[], args: Row | null) {
  // A comment's own API URL can name the comment ID instead of its parent.
  const links = browserLinks(row).filter(value => asString(value)).map(discussion)
  const resource = discussion(row.url)
  if (resource) links.push(resource)
  const target = links.find(link => link?.href && new URL(link.href).hash) ?? links[0]
  const repo = urlSlug(row.url)
  if (!target?.href || !githubRepository(args, [row, ...parents], repo ? [target.repo, repo] : [target.repo])) return null
  if (![args, row, ...parents].every(source => matchesThread(source, target.kind, target.number))) return null
  const api = serviceLink(row.url, 'api.github.com')
  const comment = api && /^\/repos\/[\w.-]+\/[\w.-]+\/(?:(issues|pulls)\/comments|pulls\/([1-9]\d*)\/reviews)\/([1-9]\d*)\/?$/.exec(new URL(api).pathname)
  let anchor: string | undefined
  if (comment) {
    const [, kind, pull, id] = comment
    if (kind !== 'issues' && (target.kind !== 'pull_request' || !sameNumber(pull, target.number))) return null
    const prefix = kind === 'issues' ? '#issuecomment-' : kind === 'pulls' ? '#discussion_r' : '#pullrequestreview-'
    anchor = prefix + id
  }
  // Only the comment's own URLs refer to the same anchor. A parent can
  // point to a different comment in the same thread.
  for (const link of links) {
    const hash = link?.href && new URL(link.href).hash
    if (!hash) continue
    if (anchor && hash !== anchor) return null
    anchor = hash
  }
  // An issue comment can belong to a PR. Its issue URL still identifies
  // the repository and number, but does not change the browser destination.
  if (asString(row.issue_url)) {
    const issue = discussion(row.issue_url)
    if (!issue || issue.repo.toLowerCase() !== target.repo.toLowerCase() || issue.number !== target.number) return null
  }
  const relation = asRecord(asRecord(row._links)?.pull_request)?.href
  if ((asString(row.pull_request_url) || asString(relation)) && target.kind !== 'pull_request') return null
  for (const raw of [row.pull_request_url, relation, ...parents.flatMap(discussionLinks)]) {
    if (asString(raw)) links.push(discussion(raw))
  }
  for (const parent of links) {
    if (!parent || parent.repo.toLowerCase() !== target.repo.toLowerCase()
      || parent.number !== target.number || parent.kind !== target.kind) return null
  }
  return target.href
}

export function githubChangeLink(row: Row, input: unknown) {
  const href = serviceLink(asString(row.display_url) ?? asString(row.html_url) ?? asString(htmlRelation(row)) ?? row.url, 'github.com')
  if (!href) return
  const args = recordedArgs(input)
  const target = discussion(href)
  if (target?.kind === 'pull_request') {
    return githubDiscussion(row, {}, args, target.kind, Number(target.number))?.href ?? undefined
  }
  const match = /^\/([\w.-]+\/[\w.-]+)\/(?:commit\/[a-f\d]{7,64}|compare\/[^/]+(?:\/[^/]+)*)\/?$/i.exec(new URL(href).pathname)
  if (match && [...pullNumbers(args), ...pullNumbers(row)].every(value => value == null)
    && githubRepository(args, [row], [match[1]!])) return href
  return undefined
}
