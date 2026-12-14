import { isSecretJsonValue } from '../../components/primitives/structured-payload'
import { asRecord } from '../../lib/json-coerce'
import { serviceLink, type Row } from './connector-model'

// Detail views receive either structured arguments or a complete serialized input.
// Timeline scope only uses the structured arguments carried on the call itself.
export function githubArgs(input: unknown): Row | null {
  if (typeof input !== 'string') return asRecord(input)
  try { return asRecord(JSON.parse(input)) } catch { return null }
}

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

// GitHub treats both parts case-insensitively. Conflicting or malformed
// coordinates never establish a project or corroborate a browser link.
export function githubRepository(args: Row | null, results: readonly Row[] = [], links: readonly string[] = []): string | null {
  const candidates: unknown[] = [...links]
  if (args?.owner != null || args?.repo != null) {
    if (!component(args.owner) || !component(args.repo)) return null
    candidates.push(args.owner + '/' + args.repo)
  }
  for (const source of args ? [args, ...results] : results) {
    for (const key of ['repository_full_name', 'repo_full_name']) {
      if (source[key] != null) candidates.push(source[key])
    }
    if (source.repository_url != null) candidates.push(urlSlug(source.repository_url))
  }
  for (const row of results) {
    const base = asRecord(asRecord(row.base)?.repo)
    if (base?.full_name != null) candidates.push(base.full_name)
    const repo = typeof row.repository === 'string' ? row.repository : asRecord(row.repository)?.full_name
    if (repo != null) candidates.push(repo)
  }
  const names = new Set(candidates.map(githubSlug))
  return names.size === 1 ? names.values().next().value ?? null : null
}
