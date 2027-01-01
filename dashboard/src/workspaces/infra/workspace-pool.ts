import { useCallback, useEffect, useEffectEvent, useRef, useState } from 'react'
import { apiGetV2, apiMutateV2, authSession, canAccessAdmin, currentSessionEpoch, isEpochCurrent } from '../../core'
import { Schema } from '../../lib/wire-schema'

const path = '/api/v1/infra/sandboxes/workspace-pool'
const positive = Schema.Int.pipe(Schema.between(1, Number.MAX_SAFE_INTEGER))
const count = Schema.NonNegativeInt.pipe(Schema.lessThanOrEqualTo(Number.MAX_SAFE_INTEGER))
const name = Schema.NonEmptyString
const receipt = Schema.Struct({
  at: Schema.Finite, tool: Schema.NullOr(name), turn_kind: Schema.NullOr(Schema.Literal('direct', 'autonomous')),
  task_id: Schema.NullOr(name), goal_ids: Schema.NullOr(Schema.Array(name)),
})
const hourly = Schema.Struct({
  at: count, boots: count, requests: count, probes: count, wait_ms: count, busy_ms: count, idle_ms: count,
})
const history = Schema.Struct({
  since: positive, as_of: positive, interrupted: Schema.NullOr(positive), hours: Schema.Array(hourly),
}).pipe(Schema.filter(h => h.since <= h.as_of && h.hours.length <= 168
  && (h.interrupted === null || (h.since <= h.interrupted && h.interrupted <= h.as_of))
  && h.hours.every(({ at }, i) => at % 3600 === 0 && at <= h.as_of && at + 3600 > h.since
    && at > h.as_of - 168 * 3600 && (i === 0 || at > h.hours[i - 1]!.at))))
const capacity = Schema.Struct({
  max_cpus: positive, max_memory_mib: positive, guest_cpus: positive, guest_memory_mib: positive,
  reserved_cpus: count, reserved_memory_mib: count, available_cpus: count, available_memory_mib: count,
  starting: count, busy: count, idle: count, releasing: count, unconfirmed: count, stopping: Schema.Boolean,
  queued_jobs: count, running_jobs: count, releasing_jobs: count,
  workspace_queue: Schema.optional(Schema.Struct({ waiting: count, limit: positive })),
}).pipe(Schema.filter(c => c.guest_cpus <= c.max_cpus && c.guest_memory_mib <= c.max_memory_mib
  && c.available_cpus <= Math.max(0, c.max_cpus - c.reserved_cpus)
  && c.available_memory_mib <= Math.max(0, c.max_memory_mib - c.reserved_memory_mib)
  && (!c.stopping || (!c.available_cpus && !c.available_memory_mib))))
const scheduler = Schema.Struct({ capacity, history: Schema.NullOr(history) })
const guest = Schema.Struct({
  keeper: name, state: Schema.Literal('running', 'stopped'), cpus: positive, memory: positive,
  id: Schema.optional(name), generation: Schema.optional(name),
  cpu_cores: Schema.optional(Schema.NullOr(Schema.Finite.pipe(Schema.between(0, Number.MAX_SAFE_INTEGER)))),
  rss_bytes: Schema.optional(count), age_sec: Schema.optional(count),
  users: Schema.optional(count), idle_left_sec: Schema.optional(count),
  operator_console: Schema.optional(Schema.Boolean), terminal: Schema.optional(Schema.Boolean),
  requests: Schema.optional(Schema.Array(receipt)), last_request: Schema.optional(Schema.NullOr(receipt)),
}).pipe(Schema.filter(row => (row.users === 0) === (row.idle_left_sec !== undefined)
  && (row.requests?.length ?? 0) + (row.terminal ? 1 : 0) <= (row.users ?? 0)))
const metrics = {
  cpu_percent: Schema.NullOr(Schema.Finite.pipe(Schema.between(0, 100))),
  memory_total: positive, memory_available: count, disk_total: positive, disk_available: count,
  guests: Schema.NullOr(Schema.Array(guest)),
}
const resources = Schema.Struct(metrics)
const fits = (u: Schema.Schema.Type<typeof resources>) =>
  u.memory_available <= u.memory_total && u.disk_available <= u.disk_total
const usage = Schema.Struct({
  ...metrics,
  max_cpus: positive, max_memory_mib: positive, guest_cpus: positive, guest_memory_mib: positive,
  idle_sec: positive, shim_source: name,
  worker_hash: Schema.optional(name), worker_current: Schema.optional(Schema.Boolean),
  scheduler: Schema.optional(Schema.NullOr(scheduler)),
}).pipe(Schema.filter(row => fits(row)
  && row.guest_cpus <= row.max_cpus && row.guest_memory_mib <= row.max_memory_mib))
const host = { name, cpus: positive, memory: positive, disk: positive }
const failure = Schema.Literal('catalog', 'address', 'power', 'login', 'pin', 'identity', 'timeout', 'ssh', 'sample', 'service')
const reason = Schema.optional(failure)
const endpoints = Schema.Array(name).pipe(Schema.filter(names => names.length > 0))
const linkedWorker = Schema.Union(
  Schema.Struct({ state: Schema.Literal('unverified', 'unavailable'), endpoints, reason }),
  Schema.Struct({ state: Schema.Literal('running'), ...host, endpoints, usage: resources.pipe(Schema.filter(fits)) }),
)
const linked = Schema.optional(Schema.NullOr(Schema.Array(linkedWorker)))
const linux = { ...host, local_shim: Schema.Boolean, linked }
const worker = Schema.Union(
  Schema.Struct({ state: Schema.Literal('linux', 'unsupported', 'lima_missing', 'lima_version', 'unavailable', 'operator'), linked, reason }),
  Schema.Struct({ state: Schema.Literal('empty', 'missing', 'incomplete'), local_shim: Schema.Boolean, linked }),
  Schema.Struct({ state: Schema.Literal('stopped', 'transition'), ...linux }),
  Schema.Struct({ state: Schema.Literal('running'), ...linux, usage }),
)
const operation = Schema.Struct({
  id: name,
  action: Schema.Literal('enable', 'disable', 'verify', 'update_shim', 'update_worker', 'internet_on', 'internet_off'),
  phase: Schema.Literal('running', 'succeeded', 'failed'),
  started_at: Schema.Finite, finished_at: Schema.NullOr(Schema.Finite),
  progress: Schema.Union(
    Schema.Struct({ step: Schema.Literal('preflight', 'busy', 'assets', 'disk', 'worker', 'image', 'identity', 'idle',
      'updating', 'guest', 'saving', 'replaced', 'restored') }),
    Schema.Struct({ step: Schema.Literal('firecracker', 'kernel', 'debian'), received: count, total: positive })
      .pipe(Schema.filter(row => row.received <= row.total)),
  ),
})
const snapshot = Schema.Struct({
  selection: Schema.Literal('empty', 'disabled', 'default', 'manual', 'operator'),
  endpoint: Schema.NullOr(name), revision: name, source: Schema.NullOr(name),
  /** The operator's switch for every VM of the managed pool. A command carries it to the worker. */
  internet: Schema.Boolean,
  /** What the settings give the Linux worker. Only a declared size changes a worker that exists. */
  worker_memory: Schema.Union(
    Schema.Struct({ mib: positive, linux_mib: positive, declared: Schema.Boolean }),
    Schema.Struct({ error: name }),
  ),
  terminal_revision: Schema.optional(name),
  server_started_at: Schema.optional(Schema.Finite), server_pid: Schema.optional(positive),
  refreshing: Schema.Boolean, observed_at: Schema.NullOr(Schema.Finite),
  operation: Schema.NullOr(operation), worker: Schema.NullOr(worker),
})

export type PoolView = Schema.Schema.Type<typeof snapshot>
export type WorkspaceReceipt = Schema.Schema.Type<typeof receipt>
export type WorkspaceHistory = Schema.Schema.Type<typeof history>
export type WorkspaceCapacity = Schema.Schema.Type<typeof capacity>
export type PoolOperation = Schema.Schema.Type<typeof operation>
export type PoolAction = PoolOperation['action']
export type RunningWorker = Extract<Schema.Schema.Type<typeof worker>, { state: 'running' }>
export type LinkedWorker = Extract<Schema.Schema.Type<typeof linkedWorker>, { state: 'running' }>
export type WorkspaceGuest = Schema.Schema.Type<typeof guest>
export type MeasurementFailure = Schema.Schema.Type<typeof failure>

const MIB = 1024 * 1024

/** What the run check would change to follow the declared size, in bytes. */
export type MemoryChange = { of: 'worker' | 'guest'; bytes: number }

export function pendingMemory({ worker, worker_memory: wanted }: PoolView): MemoryChange | null {
  if ('error' in wanted || !wanted.declared || !worker || !('memory' in worker)) return null
  if (worker.memory !== wanted.mib * MIB) return { of: 'worker', bytes: wanted.mib * MIB }
  if (worker.state !== 'running') return null
  // A worker set up by an earlier build has the size and another split.
  const { usage } = worker
  const guests = Math.floor(usage.max_cpus / usage.guest_cpus)
  const guest = Math.floor((wanted.mib - wanted.linux_mib) / guests)
  return usage.guest_memory_mib === guest ? null : { of: 'guest', bytes: guest * MIB }
}

/** The size a worker set up now would get, in bytes. */
export const newWorkerMemory = ({ worker_memory: wanted }: PoolView): number | null =>
  'error' in wanted ? null : wanted.mib * MIB

export function canMonitor(worker: PoolView['worker']): boolean {
  return !!worker && (['running', 'transition', 'stopped', 'unavailable'].includes(worker.state)
    || worker.linked === null || !!worker.linked?.length)
}

const OPERATION_POLL_MS = 1_000
const RESOURCE_POLL_MS = 6_000

type PoolRequest = Pick<PoolOperation, 'id' | 'action'>
type ReceiptIssue = PoolRequest & { phase: 'checking' | 'unconfirmed' }

// Two operators can act on the same revision. The winner's action may differ.
const matches = (op: PoolOperation | null, request: PoolRequest) =>
  op?.id === request.id && op.action === request.action

// One pending read per mounted view. A write or a manual refresh retires
// that read. A lost acknowledgement is reconciled by id, never resubmitted.
export function useWorkspacePool(refreshKey: number, onSettled: () => void) {
  const [view, setView] = useState<PoolView | null>(null)
  const [failure, setFailure] = useState<string | null>(null)
  const [writing, setWriting] = useState<PoolAction | null>(null)
  const [rejected, setRejected] = useState<string | null>(null)
  const [uncertain, setUncertain] = useState<ReceiptIssue | null>(null)
  const [paused, setPaused] = useState(false)
  const [tick, setTick] = useState(0)
  const serial = useRef(0)
  const manual = useRef(false)
  const fleetKey = useRef(refreshKey)
  const posting = useRef(false)
  const awaiting = useRef<PoolRequest | null>(null)
  const observe = useEffectEvent((op: PoolOperation | null) => {
    // A missing receipt stops blocking explicit retries after the first successful read.
    // Keep its identity while monitoring any other operation the worker is running.
    const active = awaiting.current
    const expected = uncertain ?? active
    if (expected !== null) {
      if (matches(op, expected)) setUncertain(null)
      else if (uncertain?.phase !== 'unconfirmed') {
        setUncertain({ phase: 'unconfirmed', id: expected.id, action: expected.action })
      }
    }
    awaiting.current = op?.phase === 'running' ? op : null
    if (op && op.phase !== 'running'
      && ((active && matches(op, active)) || (uncertain && matches(op, uncertain)))) onSettled()
  })
  const refresh = useCallback(() => {
    manual.current = true
    setTick(x => x + 1)
  }, [])

  useEffect(() => {
    if (writing || !canAccessAdmin(authSession.peek())) return
    const fleetRefresh = fleetKey.current !== refreshKey
    fleetKey.current = refreshKey
    if (paused && !manual.current && !fleetRefresh && !awaiting.current) return
    const controller = new AbortController()
    const mine = ++serial.current
    const epoch = currentSessionEpoch()
    let timer: ReturnType<typeof setTimeout> | undefined
    let pending = false
    const current = () => !controller.signal.aborted && serial.current === mine && isEpochCurrent(epoch)
    const read = async () => {
      clearTimeout(timer)
      if (!current() || pending || document.hidden) return
      pending = true
      const url = manual.current ? path + '?refresh=1' : path
      manual.current = false
      const result = await apiGetV2<PoolView>(url, {
        signal: controller.signal, decode: Schema.decodeUnknownSync(snapshot),
      })
      pending = false
      if (!current()) return
      if (!result.ok) {
        if (result.error.kind === 'unauthorized' || result.error.kind === 'forbidden') setView(null)
        setFailure('워커 상태를 읽지 못했습니다. 연결과 관리자 권한을 확인하세요.')
        if (!paused || awaiting.current) timer = setTimeout(read, RESOURCE_POLL_MS)
        else document.removeEventListener('visibilitychange', read)
        return
      }
      const next = result.value
      setFailure(null)
      setView(next)
      const op = next.operation
      observe(op)
      if (next.refreshing || op?.phase === 'running') timer = setTimeout(read, OPERATION_POLL_MS)
      else if (!paused && canMonitor(next.worker)) {
        timer = setTimeout(read, RESOURCE_POLL_MS)
      }
      else if (paused) document.removeEventListener('visibilitychange', read)
    }
    document.addEventListener('visibilitychange', read)
    void read()
    return () => {
      controller.abort()
      clearTimeout(timer)
      document.removeEventListener('visibilitychange', read)
    }
  }, [tick, refreshKey, paused, writing])

  const start = async (action: PoolAction, revision: string) => {
    if (posting.current || awaiting.current || failure || view?.revision !== revision || view.operation?.phase === 'running'
      || !canAccessAdmin(authSession.peek())) return
    posting.current = true
    serial.current++
    setWriting(action)
    setRejected(null)
    setUncertain(null)
    const epoch = currentSessionEpoch()
    const result = await apiMutateV2<PoolOperation>('POST', path, { action, revision }, {
      decode: Schema.decodeUnknownSync(operation),
    })
    posting.current = false
    if (!isEpochCurrent(epoch)) return
    if (result.ok && result.value.id === revision && result.value.action === action) {
      awaiting.current = result.value
      setView({ ...view, operation: result.value })
    } else if (!result.ok && result.error.kind === 'conflict_cas') {
      setRejected('다른 작업이 시작됐거나 설정이 바뀌었습니다. 새 상태를 확인하세요.')
    } else if (!result.ok && ['forbidden', 'unauthorized', 'csrf_rejected'].includes(result.error.kind)) {
      setRejected('요청이 거절되었습니다. 관리자 로그인을 확인한 뒤 다시 시도하세요.')
    } else if (!result.ok && (result.error.kind === 'validation' || result.error.kind === 'not_found')) {
      setRejected('현재 설정에서는 이 작업을 시작할 수 없습니다. 상태를 다시 확인하세요.')
    } else if (!result.ok && (result.error.code === 'store_unavailable' || result.error.code === 'server_booting')) {
      setRejected('서버가 아직 설정을 읽을 수 없어 작업을 시작하지 않았습니다. 잠시 후 다시 시도하세요.')
    } else {
      awaiting.current = { id: revision, action }
      setUncertain({ phase: 'checking', id: revision, action })
    }
    setWriting(null)
    refresh()
  }
  const checkNow = () => {
    setRejected(null)
    refresh()
  }
  return { view, failure, writing, rejected, uncertain, paused, setPaused, refresh: checkNow, start }
}
