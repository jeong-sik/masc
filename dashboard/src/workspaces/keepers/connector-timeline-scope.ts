import { githubRepository } from './connector-github-identity'
import { isSecretJsonValue } from '../../components/primitives/structured-payload'
import { isRecord } from '../../lib/type-guards'
import { atlassianSite, jiraProjectKey } from './connector-atlassian'
import type { Receipt } from './external-activity'
import type { KeeperToolCallEntry } from './types'

export const scopeGroups = {
  tenant: '워크스페이스 · 서버',
  account: '연결 계정',
  project: '프로젝트',
  installation: 'Webhook 설치',
  binding: 'Webhook 연결',
  eventSource: 'CloudEvents 발생원',
  task: 'Task',
  goal: 'Goal',
  patch: '패치',
} as const

export interface AccountCoordinate {
  readonly keeper: string
  readonly provider: string
  readonly account: string
}

export interface ActivityScope {
  readonly account?: AccountCoordinate
  readonly group: keyof typeof scopeGroups
  readonly key: string
  readonly label: string
  /** The row already displays the parent tenant or installation. */
  readonly rowLabel?: string
  readonly service?: string
}

// A human-readable name isn't an identity. In particular T1, T10 and a
// server on another provider called T1 must stay independent of fuzzy search.
export function activityScope(group: Exclude<ActivityScope['group'], 'binding' | 'eventSource'>, label: string, service?: string): ActivityScope {
  return { group, label, service, key: JSON.stringify([group, service, label]) }
}

// The same account alias in another Keeper or provider can belong to
// another tenant. Only an explicit connection identity establishes a scope.
export function connectionAccountScope(keeper: string, provider: string, account: string): ActivityScope {
  return { ...activityScope('account', keeper + ' / ' + account, provider), rowLabel: account,
    account: { keeper, provider, account } }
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
    const event = receipt.kind === 'webhook_in' && receipt.delivery?.cloudEvent
    if (event) {
      const rowLabel = event.source ?? '발생원 ' + event.sourceKey.slice(0, 8)
      scopes.push({
        group: 'eventSource', service: 'webhook', key: JSON.stringify(['eventSource', 'webhook', event.sourceKey]),
        label: [receipt.installation, receipt.label, rowLabel].join(' / '), rowLabel,
      })
    }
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
  const site = atlassianSite(args)
  if (!site) return []
  const scopes = [activityScope('tenant', site, 'atlassian')]
  const requested = jiraProjectKey(coordinate(args.issueIdOrKey))?.toUpperCase()
  const project = args.projectKey == null ? requested : coordinate(args.projectKey)?.toUpperCase()
  if (project && (!requested || requested === project)) {
    scopes.push({ ...activityScope('project', site + '/' + project, 'atlassian'), rowLabel: project })
  }
  return scopes
}

// Google Calendar IDs may be "primary", plus-addressed emails, or holiday/group
// addresses (e.g. en.korean#holiday@group.v.calendar.google.com). Reject
// arbitrary text or secret values.
function googleCalendarId(raw: unknown): string | null {
  return typeof raw === 'string' && /^[\p{L}\p{N}_.@+#-]+$/u.test(raw) && raw !== '.' && raw !== '..'
    && !isSecretJsonValue(raw) ? raw : null
}

// Google Chat space names take "spaces/<id>" (or bare "<id>").
function googleChatSpace(raw: unknown): string | null {
  if (typeof raw !== 'string') return null
  const trimmed = raw.startsWith('spaces/') ? raw.slice('spaces/'.length) : raw
  return coordinate(trimmed)
}

// Work IDs have their own contracts (Validation.Task_id and Goal_id_rule).
// A Goal keeps its exact spelling, including interior spaces and punctuation.
export function workGoalId(raw: unknown): string | null {
  return typeof raw === 'string' && raw !== '' && !/^[ \t\n\r\f]|[ \t\n\r\f]$/.test(raw)
    && !isSecretJsonValue(raw) ? raw : null
}

export function workScopes(task?: unknown, goal?: unknown): ActivityScope[] {
  const taskId = typeof task === 'string' && /^[A-Za-z0-9_:-]{1,128}$/.test(task) && !isSecretJsonValue(task)
    ? task : null
  const goalId = workGoalId(goal)
  return [...(taskId ? [activityScope('task', taskId)] : []), ...(goalId ? [activityScope('goal', goalId)] : [])]
}

export function callScopes(provider: string, entry: KeeperToolCallEntry, args: unknown = entry.input): ActivityScope[] {
  return argumentScopes(provider, args).concat(workScopes(entry.task_id))
}

export function argumentScopes(provider: string, args: unknown): ActivityScope[] {
  const scopes: ActivityScope[] = []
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
      case 'googledrive': {
        const sharedDrive = coordinate(args.sharedDriveId ?? args.driveId)
        if (sharedDrive) scopes.push(activityScope('tenant', sharedDrive, provider))
        const fileId = coordinate(args.fileId ?? args.folderId)
        if (fileId) scopes.push(activityScope('project', fileId, provider))
        break
      }
      case 'googledocs': {
        const docId = coordinate(args.documentId ?? args.fileId)
        if (docId) scopes.push(activityScope('project', docId, provider))
        break
      }
      case 'googlesheets': {
        const sheetId = coordinate(args.spreadsheetId ?? args.fileId)
        if (sheetId) scopes.push(activityScope('project', sheetId, provider))
        break
      }
      case 'googleslides': {
        const presId = coordinate(args.presentationId ?? args.fileId)
        if (presId) scopes.push(activityScope('project', presId, provider))
        break
      }
      case 'googletasks': {
        const id = args.taskListId ?? (isRecord(args.filter) ? args.filter.taskListId : null)
        const list = id === '~default' ? id : coordinate(id)
        if (list) scopes.push(activityScope('project', list, provider))
        break
      }
      case 'googlecalendar': {
        const calendarId = googleCalendarId(args.calendarId ?? args.calendar_id)
        if (calendarId) scopes.push(activityScope('tenant', calendarId, provider))
        break
      }
      case 'googlechat': {
        const space = googleChatSpace(args.spaceName ?? args.space ?? args.parent)
        if (space) scopes.push(activityScope('tenant', space, provider))
        break
      }
    }
  }
  return scopes
}
