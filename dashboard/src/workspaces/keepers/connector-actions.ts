import { pageInfo } from './connector-pagination'
import { githubRepository } from './connector-github-identity'
import { asRecord, asString } from '../../lib/json-coerce'
import { githubPerson } from './connector-repository'
import {
  collection, hasError, list, meta, nonnegativeInt, operations, recordedArgs, serviceLink,
  type ActionStep, type ConnectorItem, type Registration, type Row, type Template,
} from './connector-model'

function digits(value: unknown) {
  return typeof value === 'string' && /^\d+$/.test(value) ? value : nonnegativeInt(value)
}

function instant(raw: unknown) {
  const value = asString(raw)
  return value && /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?(?:Z|[+-]\d\d:\d\d)$/.test(value)
    && Number.isFinite(Date.parse(value)) ? value : undefined
}

function timing(row: Row) {
  const start = instant(row.started_at ?? row.run_started_at)
  // updated_at is not an end timestamp. The MCP projection may omit both.
  const end = instant(row.completed_at)
  const durationMs = start && end ? Date.parse(end) - Date.parse(start) : undefined
  if (durationMs === undefined || durationMs < 0) return { start, end }
  const seconds = durationMs / 1000
  const elapsed = (seconds >= 60 ? Math.floor(seconds / 60) + '분 ' : '') + Number((seconds % 60).toFixed(3)) + '초'
  return { start, end, elapsed, durationMs }
}

function outcome(row: Row) {
  const status = asString(row.status)
  return status === 'completed' ? asString(row.conclusion) ?? status : status
}

function actionLink(row: Row, job: boolean, args: Row | null, parents: readonly Row[]) {
  const href = serviceLink(row.html_url, 'github.com')
  if (!href) return null
  const match = /^\/([^/]+\/[^/]+)\/actions\/runs\/(\d+)(?:\/job\/(\d+))?\/?$/.exec(new URL(href).pathname)
  if (!match) return null
  const project = githubRepository(args, [row, ...parents], [match[1]!])
  if (!project
    || (args?.run_id != null && digits(args.run_id) !== match[2])) return null
  const run = digits(job ? row.run_id : row.id)
  if (run !== match[2] || (job ? digits(row.id) !== match[3] : match[3] !== undefined)) return null
  return { href, project }
}

function commit(row: Row) {
  const sha = asString(row.head_sha)
  return sha && /^(?:[a-f0-9]{40}|[a-f0-9]{64})$/i.test(sha) ? sha : undefined
}

function workflow(row: Row, args: Row | null, parents: readonly Row[] = []): ConnectorItem | null {
  const title = asString(row.name) ?? asString(row.display_title)
  const status = outcome(row)
  if (!title || !digits(row.id) || !status) return null
  const link = actionLink(row, false, args, parents)
  const actor = githubPerson('actor', row.triggering_actor ?? row.actor)
  const display = asString(row.display_title)
  const { durationMs, ...times } = timing(row)
  return {
    kind: 'deployment', title, href: link?.href ?? null, people: actor ? [actor] : [],
    durationMs, metadata: meta({
      status, branch: row.head_branch, runNumber: digits(row.run_number), project: link?.project ?? (!row.html_url && githubRepository(args, [row, ...parents])),
      actor: (actor?.handle ?? actor?.name)?.toLowerCase(), event: row.event, attempt: digits(row.run_attempt), commit: commit(row),
      ...times, updated: instant(row.updated_at),
    }),
    excerpt: display !== title ? display : undefined,
  }
}

function step(raw: unknown): ActionStep | undefined {
  const row = asRecord(raw)
  if (!row || hasError(row)) return
  const name = asString(row.name)
  const number = digits(row.number)
  const status = outcome(row)
  if (!name || !number || !status) return
  return { name, number, status, elapsed: timing(row).elapsed }
}

function job(row: Row, args: Row | null, parents: readonly Row[] = []): ConnectorItem | null {
  const title = asString(row.name)
  const status = outcome(row)
  if (!title || !digits(row.id) || !status) return null
  if (row.steps != null && !Array.isArray(row.steps)) return null
  const link = actionLink(row, true, args, parents)
  const steps: ActionStep[] = []
  for (const raw of Array.isArray(row.steps) ? row.steps : []) {
    const item = step(raw)
    if (!item) return null
    steps.push(item)
  }
  const { durationMs, ...times } = timing(row)
  return {
    kind: 'deployment', title, href: link?.href ?? null, steps,
    durationMs, metadata: meta({
      status, project: link?.project, branch: row.head_branch, commit: commit(row), attempt: digits(row.run_attempt),
      ...times, host: row.runner_name,
    }),
  }
}

function standalone(row: Row): ConnectorItem | null {
  const item = step(row)
  const { durationMs, ...times } = timing(row)
  return item ? {
    kind: 'test', title: item.name, href: null,
    durationMs, metadata: meta({ status: item.status, step: item.number, ...times }),
  } : null
}

function actions(key: 'workflow_runs' | 'jobs' | 'run'): Template['decode'] {
  return (value, envelope, input) => {
    const args = recordedArgs(input)
    const items = key === 'run' ? [value] : Array.isArray(value) ? value : envelope?.[key]
    const decode = key === 'jobs' ? job : workflow
    return list(items, row => decode(row, args))
  }
}

function definition(row: Row, args: Row | null, parents: readonly Row[]): ConnectorItem | null {
  const title = asString(row.name)
  const link = serviceLink(row.html_url, 'github.com')
  const match = link && /^\/([\w.-]+\/[\w.-]+)\/(?:actions\/workflows|blob)\/(.+)$/.exec(new URL(link).pathname)
  const href = match && githubRepository(args, [row, ...parents], [match[1]!]) ? link : null
  return title ? { kind: 'deployment', title, href,
    metadata: meta({ status: row.state, path: row.path, updated: instant(row.updated_at) }) } : null
}

function artifact(row: Row): ConnectorItem | null {
  const title = asString(row.name)
  const size = nonnegativeInt(row.size_in_bytes)
  const run = asRecord(row.workflow_run)
  return title ? { kind: 'file', title, href: null,
    metadata: meta({ size: size && size + ' B', branch: run?.head_branch, commit: run && commit(run),
      status: row.expired === true ? '만료' : undefined, updated: instant(row.updated_at) }) } : null
}

type ActionItem = (row: Row, args: Row | null, parents: readonly Row[]) => ConnectorItem | null

// The consolidated API nests its page under the method-specific field.
// Reuse the same item readers and retain the inner page's reported total.
function actionList(field: string, items: string, read: ActionItem): Template['decode'] {
  return (_, row, input) => {
    if (!row) return null
    const args = recordedArgs(input)
    const page = asRecord(row[field]) ?? row
    if (hasError(page)) return null
    const context = read === job && args?.resource_id != null ? { ...args, run_id: args.resource_id } : args
    const parents = page === row ? [row] : [row, page]
    const result = list(page[items], item => read(item, context, parents))
    return result && { ...result, page: pageInfo('github', page, result.items.length, input, result.page) }
  }
}

function actionGet(field: string, read: ActionItem): Template['decode'] {
  return (_, row, input) => {
    const args = recordedArgs(input)
    if (!row) return null
    const item = Object.hasOwn(row, field) ? row[field] : row
    return list([item], entry => {
      const result = read(entry, args, entry === row ? [] : [row])
      const id = digits(args?.resource_id)
      return result && id && digits(entry.id) !== id ? { ...result, href: null } : result
    })
  }
}

const actionListMethods = new Map([
  ['list_workflows', { operation: '워크플로 목록', decode: actionList('workflows', 'workflows', definition) }],
  ['list_workflow_runs', { operation: 'Actions 실행', decode: actionList('workflow_runs', 'workflow_runs', workflow) }],
  ['list_workflow_jobs', { operation: 'Actions 작업', decode: actionList('workflow_jobs', 'jobs', job) }],
  ['list_workflow_run_artifacts', { operation: 'Actions 산출물', decode: actionList('artifacts', 'artifacts', artifact) }],
])

const actionGetMethods = new Map([
  ['get_workflow', { operation: '워크플로', decode: actionGet('workflow', definition) }],
  ['get_workflow_run', { operation: 'Actions 실행 상세', decode: actionGet('workflow_run', workflow) }],
  ['get_workflow_job', { operation: 'Actions 작업 상세', decode: actionGet('workflow_job', job) }],
])

export const actionTemplates: Registration[] = [
  ['github_actions_list', { service: 'github', operation: 'Actions 목록', methods: actionListMethods, decode: () => null }],
  ['github_actions_get', { service: 'github', operation: 'Actions 조회', methods: actionGetMethods, decode: () => null }],
  ...operations('github', ['list_workflow_runs', 'actions_list_workflow_runs', 'fetch_commit_workflow_runs'],
    'Actions 실행', actions('workflow_runs')),
  ...operations('github', ['get_workflow_run'], 'Actions 실행', actions('run')),
  ...operations('github', ['list_jobs_for_workflow_run', 'fetch_workflow_run_jobs'], 'Actions 작업', actions('jobs')),
  ...operations('github', ['fetch_workflow_job_steps'], 'Actions 단계', collection('steps', standalone)),
]
