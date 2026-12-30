import type { SshPool } from './sandboxes-model'
import type { LinkedWorker, PoolView, RunningWorker, WorkspaceGuest, WorkspaceReceipt } from './workspace-pool'

type Worker = RunningWorker | LinkedWorker
type Binding = { keeper: string; pool: SshPool }

export interface Route {
  readonly keeper: string
  readonly guest: WorkspaceGuest | null
  readonly binding: Binding | null
  readonly kind: 'managed' | 'label' | 'check' | 'standby'
}

export interface WorkerGroup {
  readonly host: Worker
  readonly managed: boolean
  readonly endpoints: readonly string[]
  readonly assigned: number | null
  readonly running: number | null
  readonly routes: readonly Route[]
}

function group(host: Worker, endpoint: string | null, pools: readonly SshPool[], complete: boolean): WorkerGroup {
  const managed = 'local_shim' in host
  const endpoints = managed ? (endpoint ? [endpoint] : []) : host.endpoints
  // Match the endpoint by its registry key, never by a substring of its name,
  // the worker's hostname, or its last command. Multiple aliases share a VMM list.
  const bindings = new Map<string, Binding>()
  let known = complete && endpoints.length > 0
  for (const name of endpoints) {
    const pool = pools.find(p => p.name === name)
    if (!pool?.keepers || (managed && pool.channel !== 'FIRECRACKER_DEFAULT' && pool.channel !== 'FIRECRACKER_POOL')) {
      known = false
      continue
    }
    for (const keeper of pool.keepers) bindings.set(keeper, { keeper, pool })
  }
  if (!known) bindings.clear()
  const guests = host.usage.guests
  const routes: Route[] = []
  const seen = new Set<string>()
  for (const guest of guests ?? []) {
    const keeper = guest.keeper
    const check = managed && keeper === '.install'
    // A linked Linux login can host more than one MASC workspace. Even
    // an exact label match there does not identify this server as the caller.
    const binding = check || guest.state === 'stopped' ? null : bindings.get(keeper) ?? null
    if (binding) seen.add(keeper)
    routes.push({ keeper, guest, binding, kind: check ? 'check' : managed && binding ? 'managed' : 'label' })
  }
  for (const [keeper, binding] of bindings) {
    if (!seen.has(keeper)) routes.push({ keeper, guest: null, binding, kind: 'standby' })
  }
  return {
    host, managed, endpoints, assigned: known ? bindings.size : null,
    running: guests?.filter(g => g.state === 'running').length ?? null, routes,
  }
}

export function inventory(view: PoolView, pools: readonly SshPool[], complete: boolean) {
  const worker = view.worker
  const groups: WorkerGroup[] = []
  const excluded = (worker?.linked ?? []).filter(w => w.state !== 'running')
  const managed = worker?.state === 'running' ? group(worker, view.endpoint, pools, complete) : null
  if (managed) groups.push(managed)
  for (const host of worker?.linked ?? []) {
    if (host.state === 'running') groups.push(group(host, null, pools, complete))
  }
  const missingManaged = worker?.state === 'unavailable' || worker?.state === 'transition' || worker?.state === 'missing'
  const measured = groups.filter(g => g.running !== null)
  const linked = measured.filter(g => !g.managed)
  const unmeasured = groups.filter(g => g.running === null)
  const registryMissing = worker?.linked === null
  const linkedPartial = registryMissing || excluded.length > 0 || unmeasured.some(g => !g.managed)
  const partial = linkedPartial || missingManaged || managed?.running === null
  const count = (rows: WorkerGroup[]) => rows.reduce((n, g) => n + (g.running ?? 0), 0)
  const running = measured.flatMap(g => g.routes.filter(r => r.guest?.state === 'running'))
  return {
    groups, managed, excluded, registryMissing, partial,
    visible: groups.length > 0 || excluded.length > 0 || registryMissing,
    total: count(measured), measured: measured.length,
    locations: measured.flatMap(g => g.routes.filter(r => r.guest?.state === 'running').map(r =>
      `${g.host.name} · ${r.kind === 'check' ? '설치 점검' : r.keeper}${r.kind === 'label' ? ' (VM 라벨)' : ''}`)),
    linked: count(linked), linkedPartial, linkedHosts: linked.length,
    unmatched: running.filter(r => r.kind === 'label').length,
    checks: running.filter(r => r.kind === 'check').length,
  }
}

export type Inventory = ReturnType<typeof inventory>
export type Filter = 'all' | 'running' | 'unmatched'
export type Order = 'state' | 'cpu_cores' | 'rss_bytes' | 'age_sec'
export type Query = { filter: Filter; text: string; order: Order }

// A linked account can be shared by different MASC installations. Only the
// managed worker can join a grant to a channel sent by this server.
export function routeReceipts(managed: boolean, row: Route): readonly WorkspaceReceipt[] {
  const guest = row.guest
  if (!managed || row.kind === 'check' || guest?.state !== 'running' || !guest.generation) return []
  return guest.requests?.length ? guest.requests : guest.last_request ? [guest.last_request] : []
}

function accepts(row: Route, filter: Filter): boolean {
  return filter === 'all' || (row.guest?.state === 'running' && (filter === 'running' || row.kind === 'label'))
}

export function selectGroups(groups: readonly WorkerGroup[], { filter, text, order }: Query) {
  const term = text.trim().toLocaleLowerCase()
  const matches = (value: string | undefined) => !!value && value.toLocaleLowerCase().includes(term)
  const value = (row: Route) => order === 'state' ? 0 : row.guest?.[order] ?? -1
  const rank = (row: Route) => {
    if (!row.guest) return 3
    if (row.guest.state === 'stopped') return 4
    if (order !== 'state') return 0
    return row.guest.users === undefined ? 1 : row.guest.users > 0 ? 0 : 2
  }
  const compare = (a: Route, b: Route) => rank(a) - rank(b) || value(b) - value(a)
    || a.keeper.localeCompare(b.keeper)
  return groups.flatMap(g => {
    const workerMatch = !term || matches(g.host.name) || g.endpoints.some(matches)
    const routes = g.routes.filter(r => accepts(r, filter)
      && (workerMatch || matches(r.keeper) || matches(r.guest?.id) || matches(r.guest?.generation)
        || routeReceipts(g.managed, r).some(call =>
          matches(call.task_id ?? undefined) || matches(call.tool ?? undefined) || call.goal_ids?.some(matches))))
      .sort(compare)
    if (!routes.length && (filter !== 'all' || !workerMatch)) return []
    return [{ ...g, routes }]
  }).sort((a, b) => {
    const first = a.routes[0]
    const second = b.routes[0]
    if (order !== 'state' && first && second) return compare(first, second)
    return (b.running ?? -1) - (a.running ?? -1) || Number(b.managed) - Number(a.managed)
  })
}

export interface Point {
  readonly at: number
  readonly total: number
  readonly partial: boolean
  readonly locations: readonly string[]
}

export function addPoint(previous: readonly Point[], point: Point): readonly Point[] {
  const last = previous.at(-1)
  if (last?.at === point.at) return previous
  // Keep actual observation times, including holes caused by a hidden or paused tab.
  if (last && point.at < last.at) return [point]
  return [...previous.filter(p => point.at - p.at < 300), point]
}
