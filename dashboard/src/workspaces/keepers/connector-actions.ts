import { asRecord, asString } from '../../lib/json-coerce'
import { githubPerson } from './connector-repository'
import {
  collection, hasError, list, meta, nonnegativeInt, operations, serviceLink,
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

function actionLink(row: Row, job: boolean, args: Row | null) {
  const href = serviceLink(row.html_url, 'github.com')
  if (!href) return null
  const match = /^\/([^/]+\/[^/]+)\/actions\/runs\/(\d+)(?:\/job\/(\d+))?\/?$/.exec(new URL(href).pathname)
  if (!match) return null
  const repo = match[1]!.toLowerCase()
  const [owner, name] = repo.split('/')
  const fullNames = [asRecord(row.repository)?.full_name, args?.repo_full_name, args?.repository_full_name]
  if (fullNames.some(value => value != null && asString(value)?.toLowerCase() !== repo)
    || (args?.owner != null && asString(args.owner)?.toLowerCase() !== owner)
    || (args?.repo != null && asString(args.repo)?.toLowerCase() !== name)
    || (args?.run_id != null && digits(args.run_id) !== match[2])) return null
  const run = digits(job ? row.run_id : row.id)
  if (run !== match[2] || (job ? digits(row.id) !== match[3] : match[3] !== undefined)) return null
  return href
}

function commit(row: Row) {
  const sha = asString(row.head_sha)
  return sha && /^(?:[a-f0-9]{40}|[a-f0-9]{64})$/i.test(sha) ? sha : undefined
}

function workflow(row: Row, args: Row | null): ConnectorItem | null {
  const title = asString(row.name) ?? asString(row.display_title)
  const status = outcome(row)
  if (!title || !digits(row.id) || !status) return null
  const actor = githubPerson('actor', row.triggering_actor ?? row.actor)
  const display = asString(row.display_title)
  const { durationMs, ...times } = timing(row)
  return {
    kind: 'deployment', title, href: actionLink(row, false, args), people: actor ? [actor] : [],
    durationMs, metadata: meta({
      status, branch: row.head_branch, runNumber: digits(row.run_number), project: asRecord(row.repository)?.full_name,
      actor: actor?.handle ?? actor?.name, event: row.event, attempt: digits(row.run_attempt), commit: commit(row),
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

function job(row: Row, args: Row | null): ConnectorItem | null {
  const title = asString(row.name)
  const status = outcome(row)
  if (!title || !digits(row.id) || !status) return null
  if (row.steps != null && !Array.isArray(row.steps)) return null
  const steps: ActionStep[] = []
  for (const raw of Array.isArray(row.steps) ? row.steps : []) {
    const item = step(raw)
    if (!item) return null
    steps.push(item)
  }
  const { durationMs, ...times } = timing(row)
  return {
    kind: 'deployment', title, href: actionLink(row, true, args), steps,
    durationMs, metadata: meta({
      status, branch: row.head_branch, commit: commit(row), attempt: digits(row.run_attempt),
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
    let args = asRecord(input)
    if (typeof input === 'string') {
      try { args = asRecord(JSON.parse(input)) } catch { /* No recorded coordinates. */ }
    }
    const items = key === 'run' ? [value] : Array.isArray(value) ? value : envelope?.[key]
    const decode = key === 'jobs' ? job : workflow
    return list(items, row => decode(row, args))
  }
}

export const actionTemplates: Registration[] = [
  ...operations('github', ['list_workflow_runs', 'actions_list_workflow_runs', 'fetch_commit_workflow_runs'],
    'Actions 실행', actions('workflow_runs')),
  ...operations('github', ['get_workflow_run'], 'Actions 실행', actions('run')),
  ...operations('github', ['list_jobs_for_workflow_run', 'fetch_workflow_run_jobs'], 'Actions 작업', actions('jobs')),
  ...operations('github', ['fetch_workflow_job_steps'], 'Actions 단계', collection('steps', standalone)),
]
