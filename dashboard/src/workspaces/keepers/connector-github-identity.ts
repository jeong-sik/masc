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
    ? /^\/repos\/([\w.-]+\/[\w.-]+)\/(pulls|issues)\/([1-9]\d*)(?:\/(?:comments|reviews))?\/?$/.exec(pathname)
    : /^\/([\w.-]+\/[\w.-]+)\/(pull|issues)\/([1-9]\d*)(\/files)?\/?$/.exec(pathname)
  if (!match || (match[4] && match[2] !== 'pull')) return null
  const kind: ThreadKind = match[2] === 'issues' ? 'issue' : 'pull_request'
  return { href: api ? null : url, repo: match[1]!, kind, number: match[3]! }
}

function sameNumber(value: unknown, number: string) {
  return value == null || value === number || (Number.isSafeInteger(value) && String(value) === number)
}

export function githubDiscussion(row: Row, wrapper: Row, args: Row | null, kind: ThreadKind, number: number,
  collection?: Row | null) {
  const repos: string[] = []
  let href: string | null = null
  if ([args?.pr_number, args?.pullNumber, args?.issue_number, row.number, row.issue_number, row.pr_number,
    wrapper.number, wrapper.issue_number, wrapper.pr_number].some(n => !sameNumber(n, String(number)))) return null
  for (const link of [row.html_url, row.display_url, wrapper.display_url, wrapper.html_url, row.url, wrapper.url]) {
    const target = discussion(link)
    if (!target) continue
    if (target.number !== String(number)) return null
    repos.push(target.repo)
    if (kind === target.kind || (target.kind === 'pull_request' && asRecord(row.pull_request))) href ??= target.href
  }
  const project = githubRepository(args, collection ? [row, wrapper, collection] : [row, wrapper], repos)
  return project ? { project, href } : null
}

export function githubCommentLink(row: Row, parents: readonly Row[], args: Row | null) {
  const target = discussion(asString(row.html_url) ?? asString(row.display_url) ?? row.url)
  if (!target?.href || !githubRepository(args, [row, ...parents], [target.repo])) return null
  if ([args?.pr_number, args?.pullNumber, args?.issue_number,
    ...parents.flatMap(p => [p.number, p.pr_number, p.issue_number])].some(n => !sameNumber(n, target.number))) return null
  if ((args?.pr_number != null || args?.pullNumber != null) && target.kind !== 'pull_request') return null
  for (const raw of parents.flatMap(p => [p.html_url, p.display_url, p.url])) {
    if (!asString(raw)) continue
    const parent = discussion(raw)
    if (!parent || parent.repo.toLowerCase() !== target.repo.toLowerCase()
      || parent.number !== target.number || parent.kind !== target.kind) return null
  }
  return target.href
}

export function githubChangeLink(row: Row, input: unknown) {
  const href = serviceLink(asString(row.display_url) ?? asString(row.html_url) ?? row.url, 'github.com')
  if (!href) return
  const args = recordedArgs(input)
  const target = discussion(href)
  if (target?.kind === 'pull_request') {
    return githubDiscussion(row, {}, args, target.kind, Number(target.number))?.href ?? undefined
  }
  const match = /^\/([\w.-]+\/[\w.-]+)\/(?:commit\/[a-f\d]{7,64}|compare\/[^/]+(?:\/[^/]+)*)\/?$/i.exec(new URL(href).pathname)
  if (match && args?.pr_number == null && args?.pullNumber == null
    && githubRepository(args, [row], [match[1]!])) return href
  return undefined
}
