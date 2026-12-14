import { githubRepository } from './connector-github-identity'
import { isSecretJsonValue } from '../../components/primitives/structured-payload'
import { isRecord } from '../../lib/type-guards'
import { atlassianSiteOrigin, jiraProjectKey } from './connector-atlassian'
import type { Receipt } from './external-activity'
import type { KeeperToolCallEntry } from './types'

export const scopeGroups = {
  tenant: '워크스페이스 · 서버',
  project: '프로젝트',
  installation: 'Webhook 설치',
  binding: 'Webhook 연결',
  task: 'Task',
  patch: '패치',
} as const

export interface ActivityScope {
  readonly group: keyof typeof scopeGroups
  readonly key: string
  readonly label: string
  /** The row already displays the parent tenant or installation. */
  readonly rowLabel?: string
  readonly service?: string
}

// A human-readable name isn't an identity. In particular T1, T10 and a
// server on another provider called T1 must stay independent of fuzzy search.
export function activityScope(group: Exclude<ActivityScope['group'], 'binding'>, label: string, service?: string): ActivityScope {
  return { group, label, service, key: JSON.stringify([group, service, label]) }
}

export function webhookScope(installation: string, binding?: string | null): ActivityScope {
  return binding
    ? { group: 'binding', key: JSON.stringify(['binding', installation, binding]), label: installation + ' / ' + binding, rowLabel: binding }
    : activityScope('installation', installation)
}

export function receiptScopes(receipt: Receipt): ActivityScope[] {
  if (receipt.service === 'webhook') {
    const scopes = [webhookScope(receipt.installation)]
    if (receipt.label) scopes.push(webhookScope(receipt.installation, receipt.label))
    return scopes
  }
  return receipt.tenantId ? [activityScope('tenant', receipt.tenantId, receipt.service)] : []
}

// Project coordinates are structured tool arguments. Never index a query,
// an arbitrary input/output string, an auth field or a partial log preview.
function coordinate(raw: unknown): string | null {
  return typeof raw === 'string' && /^[\p{L}\p{N}_.-]+$/u.test(raw) && raw !== '.' && raw !== '..'
    && !isSecretJsonValue(raw) ? raw : null
}

// A Jira key identifies a project only within the requested site. Site
// prefixes, hostnames and root URLs share a scope. Opaque cloud IDs remain
// independent unless a future account inventory can establish their mapping.
function atlassianScopes(args: Record<string, unknown>): ActivityScope[] {
  const origin = atlassianSiteOrigin(args)
  const prefix = origin ? new URL(origin).hostname.replace(/\.atlassian\.net$/, '') : coordinate(args.cloudId)
  if (!prefix || !/^[a-z0-9-]+$/i.test(prefix) || isSecretJsonValue(prefix)) return []
  const site = prefix.toLowerCase()
  const scopes = [activityScope('tenant', site, 'atlassian')]
  const requested = jiraProjectKey(coordinate(args.issueIdOrKey))?.toUpperCase()
  const project = args.projectKey == null ? requested : coordinate(args.projectKey)?.toUpperCase()
  if (project && (!requested || requested === project)) {
    scopes.push({ ...activityScope('project', site + '/' + project, 'atlassian'), rowLabel: project })
  }
  return scopes
}

export function callScopes(provider: string, entry: KeeperToolCallEntry): ActivityScope[] {
  const scopes: ActivityScope[] = []
  const args = entry.input
  if (isRecord(args)) {
    switch (provider) {
      case 'github': {
        const repository = githubRepository(args)
        if (repository) scopes.push(activityScope('project', repository, provider))
        break
      }
      case 'sentry': {
        const org = coordinate(args.organizationSlug)
        const name = coordinate(args.projectSlug)
        if (org && name) scopes.push(activityScope('project', org + '/' + name, provider))
        break
      }
      case 'atlassian': scopes.push(...atlassianScopes(args)); break
      case 'slack':
      case 'discord': {
        const id = coordinate(provider === 'slack' ? args.team_id : args.guild_id)
        if (id) scopes.push(activityScope('tenant', id, provider))
        break
      }
    }
  }
  const task = coordinate(entry.task_id)
  if (task) scopes.push(activityScope('task', task))
  return scopes
}
