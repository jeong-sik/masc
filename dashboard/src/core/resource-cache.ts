/**
 * Centralized GET deduplicator, TTL cache, topic invalidator & 5-state Observed<T> model.
 *
 * Invariants:
 * - Forbids `{ force: true }` refetch storms on route navigation or SSE push:
 *   only `reason: 'manual'` bypasses a fresh TTL entry; `mount` / `route` / `sse`
 *   coalesce into in-flight requests and respect TTL unless invalidated by topic.
 * - A key has at most one read in flight and one read waiting. A `mount` /
 *   `route` / `sse` read asked for after the entry was invalidated, while an
 *   older read is still out, waits for that read and starts when it ends: a
 *   link slower than the change notices still answers. The older read draws a
 *   value, marked stale, and leaves a failure or an absence to the read that
 *   follows it. Access denials apply immediately. The waiting read replaces the older read once it has
 *   been out for `DEFAULT_GET_TIMEOUT_MS`: the server gives up on a dashboard
 *   request before then, so a read still out will not answer. `reason:
 *   'manual'`, and the first read after `invalidateAll` (the change stream
 *   says a view may have missed a change: a reconnect, a stream that started
 *   over, a resync), cancel the read in flight and start over.
 * - `Observed<T>` strictly separates `loading | value{data,stale,updatedAt} | absent | unreported | failed{error,retryable}`
 *   so missing data (`"없음"`) and unreported telemetry (`"미보고"`) are never confused with zero (`"0"`).
 * - Automatically clears cached entries & aborts in-flight loaders on `sessionEpoch` advance.
 */

import { batch, computed, signal, type ReadonlySignal, type Signal } from '@preact/signals-react'
import { DEFAULT_GET_TIMEOUT_MS } from '../config/constants'
import { err, type Result } from '../lib/result'
import {
  activeWorkspaceId,
  authSession,
  currentSessionEpoch,
  isEpochCurrent,
  sessionEpoch,
  type AuthSession,
} from './auth'
import { currentPermissionRevision, permissionRevision, type ApiError } from './transport'

export type Observed<T> =
  | { readonly kind: 'loading' }
  | {
    readonly kind: 'value'
    readonly data: T
    readonly stale: boolean
    readonly updatedAt: number
    readonly refreshError?: ApiError
    /** All invalidations since this snapshot were confirmed additions.
     * It may be displayed as a prior observation, never submitted as current. */
    readonly onlyAdditions?: boolean
  }
  | { readonly kind: 'absent'; readonly reason?: string }
  | { readonly kind: 'unreported'; readonly reason?: string }
  | { readonly kind: 'failed'; readonly error: ApiError; readonly retryable: boolean }

export function observedLoading<T = never>(): Observed<T> {
  return { kind: 'loading' }
}

export function observedValue<T>(data: T, updatedAt = Date.now(), stale = false): Observed<T> {
  return { kind: 'value', data, stale, updatedAt }
}

export function observedAbsent<T = never>(reason?: string): Observed<T> {
  return reason ? { kind: 'absent', reason } : { kind: 'absent' }
}

export function observedUnreported<T = never>(reason?: string): Observed<T> {
  return reason ? { kind: 'unreported', reason } : { kind: 'unreported' }
}

export function observedFailed<T = never>(error: ApiError): Observed<T> {
  return { kind: 'failed', error, retryable: error.retryable }
}

/**
 * Formats an `Observed<T>` value for display without conflating absence and zero.
 * - `absent` -> `"없음"`
 * - `unreported` -> `"미보고"`
 * - `loading` -> `"불러오는 중…"`
 * - `failed` -> `"오류"`
 * - `value(0)` -> `"0"` (NEVER `"없음"` or `"—"`)
 */
export function formatObserved<T>(
  obs: Observed<T>,
  formatValue: (value: T) => string = (v) => String(v),
): string {
  switch (obs.kind) {
    case 'loading':
      return '불러오는 중…'
    case 'absent':
      return '없음'
    case 'unreported':
      return '미보고'
    case 'failed':
      return '오류'
    case 'value':
      return formatValue(obs.data)
  }
}

/** What a view writes beside a `value` that was kept through a failed refresh (`refreshError`). */
export const RETAINED_VALUE_NOTE = '마지막 조회 · 갱신 실패'

export type FetchReason = 'mount' | 'route' | 'sse' | 'manual'

export interface CacheFetchOptions<T = unknown> {
  /** Order answers that can also arrive through a stream while this read is out. */
  readonly observedAt?: (value: T) => number
  readonly ttlMs?: number
  readonly topics?: readonly string[]
  readonly reason?: FetchReason
  readonly retainOnRetryableError?: boolean
}

/** The last value an entry held, and the failure a later read of it met when
 *  that failure may pass. `observeKeepingLastValue` shows them together. */
interface KeptValue<T> {
  readonly last: Extract<Observed<T>, { readonly kind: 'value' }>
  readonly failure: ApiError | null
}

type ReadLoader<T> = (signal: AbortSignal) => Promise<Result<T | null, ApiError>>

/** The read that waits for the read in flight and starts when it ends. Every
 *  caller who asks while it waits gets its answer, and the last caller's
 *  loader reads. */
class QueuedRead<T> {
  loader: ReadLoader<T>
  opts: CacheFetchOptions<T>
  readonly done: Promise<Observed<T>>
  private settle: (read: Promise<Observed<T>>) => void = () => {}
  private limit: ReturnType<typeof setTimeout> | null = null

  constructor(
    loader: ReadLoader<T>,
    opts: CacheFetchOptions<T>,
    /** The controller of the read it waits for. */
    readonly waitsFor: AbortController,
  ) {
    this.loader = loader
    this.opts = opts
    this.done = new Promise((resolve) => {
      this.settle = resolve
    })
  }

  /** Calls `stopWaiting` when this read still waits after `ms`. */
  waitAtMost(ms: number, stopWaiting: () => void): void {
    this.limit = setTimeout(() => {
      this.limit = null
      stopWaiting()
    }, ms)
  }

  /** Answers every caller who asked with what `read` answers. */
  answerWith(read: Promise<Observed<T>>): void {
    if (this.limit !== null) {
      clearTimeout(this.limit)
      this.limit = null
    }
    this.settle(read)
  }
}

/** Why the next read replaces the read in flight instead of waiting for it. */
type Replacement =
  /** `invalidateAll`: the change stream says a view may have missed a change
   *  (a reconnect, a stream that started over, a resync). The read out may
   *  have gone with the old connection. */
  | 'views_may_be_behind'
  /** A read waited for it until it had been out for `DEFAULT_GET_TIMEOUT_MS`. */
  | 'wait_limit'

/** The reason a replaced read is aborted with. Nothing reads it but a person
 *  looking at a cancelled request. */
function supersededReason(reason: FetchReason, sessionChanged: boolean, replacement: Replacement | null): string {
  if (reason === 'manual') return 'superseded_by_manual_read'
  if (sessionChanged) return 'superseded_by_session_change'
  switch (replacement) {
    case 'views_may_be_behind':
      return 'superseded_after_invalidate_all'
    case 'wait_limit':
      return 'superseded_after_wait_limit'
    case null:
      return 'superseded_by_invalidation'
  }
}

interface CacheEntry<T> {
  readonly state: Signal<Observed<T>>
  readonly kept: Signal<KeptValue<T> | null>
  keptView: ReadonlySignal<Observed<T>> | null
  readonly topics: Set<string>
  ttlMs: number
  updatedAt: number
  invalidated: boolean
  invalidationGen: number
  /** The last invalidation which can withdraw previously visible content. */
  recheckGen: number
  inFlightGen: number
  /** A new or cleared entry has no reader until a fetch starts. */
  epoch: number | null
  /** Caller identity, role, workspace, and permission revision of the entry. */
  callerScope: string | null
  /** Neither a loading indicator nor a failed read erases stream admission or order. */
  observedAt: number | null
  denied: ApiError | null
  frameRevision: number
  inFlight: Promise<Observed<T>> | null
  abortController: AbortController | null
  /** When the read in flight started, by `now()`. */
  readStartedAt: number
  queued: QueuedRead<T> | null
  /** Set by `invalidateAll` and by the wait limit of a waiting read: the next
   *  read replaces the read in flight instead of waiting for it. */
  replaceReadOut: Replacement | null
}

const DEFAULT_TTL_MS = 15_000

function cacheCallerScopeKey(session: AuthSession = authSession.peek()): string {
  const permRev = currentPermissionRevision()
  switch (session.kind) {
    case 'signed_in':
      return `signed_in:${session.accountId}:${session.role}:${session.workspaceId}:${session.reportedWorkspaceId ?? ''}:${session.contentAccess ?? ''}:p=${permRev}`
    case 'account_changed':
      return `account_changed:${session.previousAccountId ?? ''}:${session.nextAccountId}:p=${permRev}`
    case 'access_denied':
      return `access_denied:${session.lastAccountId}:p=${permRev}`
    case 'probing':
    case 'signed_out':
    case 'unavailable':
      return `${session.kind}:${activeWorkspaceId.peek()}:p=${permRev}`
  }
}

export class ResourceCache {
  private readonly entries = new Map<string, CacheEntry<unknown>>()
  private readonly entriesByTopic = new Map<string, Set<CacheEntry<unknown>>>()
  private readonly unsubs: Array<() => void> = []
  private readonly now: () => number
  private lastEpoch = sessionEpoch.peek()
  private lastCommittedSession: AuthSession = authSession.peek()
  private lastCallerScope = cacheCallerScopeKey(this.lastCommittedSession)

  constructor(now: () => number = () => Date.now()) {
    this.now = now
    this.unsubs.push(
      sessionEpoch.subscribe((epoch) => {
        this.lastEpoch = epoch
        this.lastCommittedSession = authSession.peek()
        this.lastCallerScope = cacheCallerScopeKey(this.lastCommittedSession)
        this.clearAll()
      }),
    )
    let authInit = false
    this.unsubs.push(
      authSession.subscribe((session) => {
        if (!authInit) {
          authInit = true
          this.lastCommittedSession = session
          this.lastCallerScope = cacheCallerScopeKey(session)
          return
        }
        // Preserve cached observations across transient same-epoch 503 probes
        // (`signed_in -> unavailable`). Any subsequent return to a different
        // caller/role/workspace, sign-out, access denial, or epoch bump clears.
        if (
          session.kind === 'unavailable'
          && sessionEpoch.peek() === this.lastEpoch
          && this.lastCommittedSession.kind === 'signed_in'
        ) {
          return
        }
        this.lastCommittedSession = session
        const nextScope = cacheCallerScopeKey(session)
        if (nextScope !== this.lastCallerScope || session.kind === 'probing') {
          this.lastCallerScope = nextScope
          this.clearAll()
        }
      }),
    )
    let workspaceInit = false
    this.unsubs.push(
      activeWorkspaceId.subscribe(() => {
        if (!workspaceInit) {
          workspaceInit = true
          this.lastCallerScope = this.currentCallerScope()
          return
        }
        const nextScope = this.currentCallerScope()
        if (nextScope !== this.lastCallerScope) {
          this.lastCallerScope = nextScope
          this.clearAll()
        }
      }),
    )
    let permInit = false
    this.unsubs.push(
      permissionRevision.subscribe(() => {
        if (!permInit) {
          permInit = true
          this.lastCallerScope = this.currentCallerScope()
          return
        }
        this.lastCallerScope = this.currentCallerScope()
        this.clearAll()
      }),
    )
  }

  private effectiveSession(session: AuthSession = authSession.peek()): AuthSession {
    if (
      session.kind === 'unavailable'
      && sessionEpoch.peek() === this.lastEpoch
      && this.lastCommittedSession.kind === 'signed_in'
    ) {
      return this.lastCommittedSession
    }
    return session
  }

  private currentCallerScope(): string {
    return cacheCallerScopeKey(this.effectiveSession())
  }

  private indexTopic(topic: string, entry: CacheEntry<unknown>): void {
    let bucket = this.entriesByTopic.get(topic)
    if (!bucket) {
      bucket = new Set()
      this.entriesByTopic.set(topic, bucket)
    }
    bucket.add(entry)
  }

  private markEntryInvalidated(entry: CacheEntry<unknown>, extension = false): void {
    entry.invalidated = true
    entry.invalidationGen += 1
    if (!extension) entry.recheckGen = entry.invalidationGen
    const cur = entry.state.peek()
    if (cur.kind !== 'value') return
    if (!cur.stale) {
      entry.state.value = extension ? { ...cur, stale: true, onlyAdditions: true } : { ...cur, stale: true }
    } else if (cur.onlyAdditions && !extension) {
      // A later addition cannot restore what a general notice withdrew.
      entry.state.value = { ...cur, onlyAdditions: false }
    }
  }

  private getOrCreate<T>(key: string, ttlMs: number, topics: readonly string[]): CacheEntry<T> {
    let entry = this.entries.get(key) as CacheEntry<T> | undefined
    if (!entry) {
      const topicSet = new Set<string>(topics)
      entry = {
        state: signal<Observed<T>>(observedLoading<T>()),
        kept: signal<KeptValue<T> | null>(null),
        keptView: null,
        topics: topicSet,
        ttlMs,
        updatedAt: 0,
        invalidated: false,
        invalidationGen: 0,
        recheckGen: 0,
        inFlightGen: -1,
        epoch: null,
        callerScope: null,
        observedAt: null,
        denied: null,
        frameRevision: 0,
        inFlight: null,
        abortController: null,
        readStartedAt: 0,
        queued: null,
        replaceReadOut: null,
      }
      this.entries.set(key, entry as CacheEntry<unknown>)
      for (const topic of topicSet) {
        this.indexTopic(topic, entry as CacheEntry<unknown>)
      }
    } else {
      entry.ttlMs = ttlMs
      if (topics.length > 0) {
        for (let i = 0; i < topics.length; i++) {
          const topic = topics[i]!
          if (!entry.topics.has(topic)) {
            entry.topics.add(topic)
            this.indexTopic(topic, entry as CacheEntry<unknown>)
          }
        }
      }
    }
    return entry
  }

  observe<T>(key: string): ReadonlySignal<Observed<T>> {
    return this.getOrCreate<T>(key, DEFAULT_TTL_MS, []).state
  }

  /**
   * The entry as a view reads it when it keeps drawing what it read while a
   * newer read fails for a reason that may pass (HTTP 5xx, a network error):
   * the last value, stale, with that failure as `refreshError`, through the
   * failure and the read that retries it. Anything else is the entry's own
   * state: a failure that will not pass, an absent answer, a cleared entry
   * and an entry that never held a value show as they are.
   *
   * The entry itself still says `failed`, so each reader of a shared entry
   * chooses for itself. `retainOnRetryableError` makes that choice in the
   * entry, for every reader, by whichever read was started first.
   */
  observeKeepingLastValue<T>(key: string): ReadonlySignal<Observed<T>> {
    const entry = this.getOrCreate<T>(key, DEFAULT_TTL_MS, [])
    if (entry.keptView === null) {
      entry.keptView = computed((): Observed<T> => {
        const cur = entry.state.value
        const kept = entry.kept.value
        if (kept === null) return cur
        if (cur.kind === 'failed' && cur.retryable) {
          return { ...kept.last, stale: true, refreshError: cur.error }
        }
        // The read that retries such a failure: the entry shows `loading`.
        if (cur.kind === 'loading' && kept.failure !== null) {
          return { ...kept.last, stale: true, refreshError: kept.failure }
        }
        return cur
      })
    }
    return entry.keptView
  }

  isFetching(key: string): boolean {
    return this.entries.get(key)?.inFlight != null
  }

  /** For views that combine multiple observed entries. A retry may be
   * loading or fail transiently while the original denial still applies. */
  accessDenied(key: string): boolean {
    return this.entries.get(key)?.denied != null
  }

  peek<T>(key: string): Observed<T> | undefined {
    const entry = this.entries.get(key) as CacheEntry<T> | undefined
    return entry?.state.peek()
  }

  /** Epoch-ms timestamp when the latest read for `key` started in the current
   *  session epoch, or `null` if no current-epoch read has started yet. */
  readStartedAt(key: string): number | null {
    const entry = this.entries.get(key)
    if (!entry || entry.epoch !== currentSessionEpoch() || entry.readStartedAt <= 0) return null
    return entry.readStartedAt
  }

  /** Publish a checked frame for an existing read. A frame cannot recreate
   * a cleared key, retire a pending invalidation, or cancel an HTTP read.
   * A later HTTP response and a frame use the same server-time ordering.
   * Without a server timestamp an HTTP read may replace frames that it
   * started after. Access denials always take precedence. */
  acceptFrame<T>(key: string, epoch: number, value: T, observedAt?: (value: T) => number): boolean {
    const entry = this.entries.get(key) as CacheEntry<T> | undefined
    const callerScope = this.currentCallerScope()
    if (!entry || epoch !== entry.epoch || entry.callerScope !== callerScope || !isEpochCurrent(epoch)) return false
    if (entry.denied || value == null || (entry.observedAt !== null && !observedAt)) return false
    return this.publish(entry, value, !entry.invalidated, 'frame', observedAt) !== null
  }

  /** A refused connection revokes the same reading as a refused fetch.
   * Other failures belong to the connection and leave the snapshot intact. */
  rejectFrame(key: string, epoch: number, error: ApiError): void {
    const entry = this.entries.get(key)
    if (!entry || epoch !== entry.epoch || !isEpochCurrent(epoch)) return
    this.denyAccess(entry, error)
  }

  private denyAccess<T>(entry: CacheEntry<T>, error: ApiError): Observed<T> | null {
    if (error.kind !== 'forbidden' && error.kind !== 'unauthorized'
        && error.status !== 401 && error.status !== 403) return null
    // A response to a read already in flight cannot restore access.
    entry.invalidationGen++
    entry.recheckGen = entry.invalidationGen
    entry.invalidated = true
    entry.denied = { ...error, retryable: false }
    const next = observedFailed<T>(entry.denied)
    batch(() => {
      entry.kept.value = null
      entry.state.value = next
    })
    return next
  }

  private publish<T>(
    entry: CacheEntry<T>, value: T | null, current: boolean, source: 'frame' | 'read',
    observedAt?: (value: T) => number,
    onlyAdditions = false,
  ): Observed<T> | null {
    const prior = entry.state.peek()
    if (observedAt && value !== null) {
      const at = observedAt(value)
      if (!Number.isFinite(at) || (entry.observedAt !== null && at < entry.observedAt)) {
        if (source === 'frame') return null
        if (prior.kind !== 'loading') return prior
        const missing = observedUnreported<T>('이전 관측보다 오래된 응답입니다.')
        entry.state.value = missing
        return missing
      }
      entry.observedAt = at
    }
    if (source === 'frame') entry.frameRevision++
    const ts = this.now()
    if (current) {
      entry.updatedAt = ts
      entry.denied = null
      entry.invalidated = false
    }
    if (value === null && prior.kind === 'absent' && prior.reason === undefined) return prior
    const published = value === null ? observedAbsent<T>() : observedValue<T>(value, ts, !current)
    const next = onlyAdditions && published.kind === 'value' ? { ...published, onlyAdditions: true } : published
    batch(() => {
      entry.kept.value = next.kind === 'value' ? { last: next, failure: null } : null
      entry.state.value = next
    })
    return next
  }

  /**
   * Deduplicated, TTL-aware resource fetch.
   * Only `reason: 'manual'` bypasses a fresh TTL entry. Route nav / SSE pushes
   * NEVER bypass fresh cache unless the topic was explicitly invalidated.
   */
  fetch<T>(
    key: string,
    loader: ReadLoader<T>,
    opts: CacheFetchOptions<T> = {},
  ): Promise<Observed<T>> {
    const ttlMs = opts.ttlMs ?? DEFAULT_TTL_MS
    const topics = opts.topics ?? []
    const reason: FetchReason = opts.reason ?? 'mount'
    const entry = this.getOrCreate<T>(key, ttlMs, topics)
    const startEpoch = currentSessionEpoch()
    const startCallerScope = this.currentCallerScope()
    if (startCallerScope !== this.lastCallerScope) {
      this.lastCallerScope = startCallerScope
      this.clearAll()
    }

    // A manual read never joins or waits for the read in flight: the operator
    // asked to read now, and a request that does not answer would otherwise
    // hold every later press with it.
    const out = entry.abortController
    if (
      reason !== 'manual'
      && entry.inFlight !== null
      && out !== null
      && entry.epoch === startEpoch
      && entry.callerScope === startCallerScope
      && entry.replaceReadOut === null
    ) {
      // Coalesce concurrent callers into the read in flight when no
      // invalidation occurred after it started.
      if (entry.inFlightGen === entry.invalidationGen) return entry.inFlight
      // The entry changed after that read started. It still answers, and one
      // more read follows it. Cancelling it instead would cancel every read on
      // a link slower than the change notices: nothing would answer until the
      // notices stopped.
      return this.readAfter(key, entry, out, loader, opts)
    }

    const cur = entry.state.peek()
    const isFresh =
      entry.epoch === startEpoch
      && entry.callerScope === startCallerScope
      && !entry.invalidated
      && cur.kind === 'value'
      && this.now() - entry.updatedAt < entry.ttlMs

    // Forbid force-refetch storms on route nav or SSE push; only manual refresh bypasses fresh TTL
    if (isFresh && reason !== 'manual') {
      return Promise.resolve(cur)
    }

    // A manual read, the first read after `invalidateAll`, a read that waited
    // past the wait limit, or a read of a new session replaces the read in
    // flight.
    if (entry.abortController !== null) {
      entry.abortController.abort(
        supersededReason(reason, entry.epoch !== startEpoch || entry.callerScope !== startCallerScope, entry.replaceReadOut),
      )
    }
    entry.replaceReadOut = null
    const controller = new AbortController()
    const fetchGen = entry.invalidationGen
    const frameRevision = entry.frameRevision
    entry.abortController = controller
    // The replaced read no longer answers for the entry. A state write below
    // that throws then leaves no finished read for later reads to join.
    entry.inFlight = null
    entry.readStartedAt = this.now()
    entry.inFlightGen = fetchGen
    entry.epoch = startEpoch
    entry.callerScope = startCallerScope

    if (cur.kind === 'value' && !cur.stale) {
      entry.state.value = { ...cur, stale: true }
    } else if (
      cur.kind === 'failed'
      || ((cur.kind === 'absent' || cur.kind === 'unreported')
        && (reason === 'manual' || reason === 'mount'))
    ) {
      // Background `sse` / `route` refreshes preserve `absent` / `unreported`
      // until the new response resolves, avoiding absent -> loading -> absent
      // spinner flashes on empty queues.
      entry.state.value = observedLoading<T>()
    }

    const publishFailure = (error: ApiError): Observed<T> => {
      const previous = entry.state.peek()
      if (opts.retainOnRetryableError && error.retryable && previous.kind === 'value') {
        const next = { ...previous, stale: true, refreshError: error }
        entry.invalidated = true
        entry.state.value = next
        return next
      }
      const next = observedFailed<T>(error)
      const kept = entry.kept.peek()
      batch(() => {
        // A failure that will not pass ends what was kept.
        entry.kept.value = error.retryable && kept !== null ? { last: kept.last, failure: error } : null
        entry.state.value = next
      })
      return next
    }

    // A read waits for this one: it reports a failure or an absence, and this
    // answer draws only a value.
    const followed = () => entry.queued !== null && entry.queued.waitsFor === controller

    const run = (async (): Promise<Observed<T>> => {
      try {
        let result: Result<T | null, ApiError>
        try {
          result = await loader(controller.signal)
        } catch (cause) {
          result = err({
            kind: 'network',
            status: null,
            code: 'loader_threw',
            message: cause instanceof Error ? cause.message : String(cause),
            retryable: true,
            cause,
          })
        }
        if (
          !isEpochCurrent(startEpoch)
          || this.currentCallerScope() !== startCallerScope
          || controller.signal.aborted
          || entry.abortController !== controller
        ) {
          return entry.state.peek()
        }
        const stillCurrentGen = fetchGen === entry.invalidationGen
        // Permission loss revokes delivery immediately, including while a
        // follow-up waits. Only a fresh successful read can admit it again.
        if (!result.ok) {
          const denial = this.denyAccess(entry, result.error)
          if (denial) return denial
        }
        if (entry.denied && !stillCurrentGen) return publishFailure(entry.denied)
        // Only two timestamped observations are comparable by source time.
        // Failure and absence cannot displace a frame delivered during the read.
        const comparable = result.ok && result.value !== null && opts.observedAt && entry.observedAt !== null
        if (frameRevision !== entry.frameRevision && !comparable) return entry.state.peek()
        if ((result.ok ? result.value === null : result.error.kind !== 'aborted') && followed()) {
          return entry.state.peek()
        }
        if (result.ok) {
          // A slower connection can receive another addition during
          // every read. Let even the first answer be seen in that case.
          const onlyAdditions = !stillCurrentGen && fetchGen >= entry.recheckGen
          return this.publish(entry, result.value, stillCurrentGen, 'read', opts.observedAt, onlyAdditions)
            ?? entry.state.peek()
        }
        if (result.error.kind === 'aborted' || result.error.kind === 'epoch_stale') {
          return entry.state.peek()
        }
        if (result.error.kind === 'not_found') {
          const prev = entry.state.peek()
          if (prev.kind === 'absent' && prev.reason === result.error.message) {
            if (stillCurrentGen) {
              entry.updatedAt = this.now()
              entry.invalidated = false
            }
            return prev
          }
          const next = observedAbsent<T>(result.error.message)
          if (stillCurrentGen) {
            entry.updatedAt = this.now()
            entry.invalidated = false
          }
          batch(() => {
            entry.kept.value = null
            entry.state.value = next
          })
          return next
        }
        return publishFailure(result.error)
      } finally {
        if (entry.abortController === controller) {
          entry.abortController = null
          entry.inFlight = null
        }
        // The read waiting for this one starts now, before anyone who awaits
        // this read hears that it ended.
        const waiting = entry.queued
        if (waiting !== null && waiting.waitsFor === controller) this.startQueued(key, entry, waiting)
      }
    })()

    // A loader that throws before it awaits has ended the read by now: a read
    // kept in flight would answer every later caller with that failure.
    if (entry.abortController === controller) entry.inFlight = run
    // A read that waited for the read this one replaced is answered by this
    // one, which started after the change it waited for.
    const waiting = entry.queued
    if (waiting !== null && waiting.waitsFor !== controller) {
      entry.queued = null
      waiting.answerWith(run)
    }
    return run
  }

  /** The read asked for while the read `out` is still in flight and older than
   *  the entry's last change. One waits per entry; it starts when `out` ends
   *  and answers every caller who asked meanwhile. A cleared entry answers it
   *  with what it left behind. */
  private readAfter<T>(
    key: string,
    entry: CacheEntry<T>,
    out: AbortController,
    loader: ReadLoader<T>,
    opts: CacheFetchOptions<T>,
  ): Promise<Observed<T>> {
    const waiting = entry.queued
    if (waiting !== null) {
      waiting.loader = loader
      waiting.opts = opts
      return waiting.done
    }
    const queued = new QueuedRead<T>(loader, opts, out)
    entry.queued = queued
    // The server gives up on a dashboard request before
    // `DEFAULT_GET_TIMEOUT_MS`: a read out that long will not answer, and the
    // read waiting for it replaces it.
    const left = Math.max(0, entry.readStartedAt + DEFAULT_GET_TIMEOUT_MS - this.now())
    queued.waitAtMost(left, () => {
      if (entry.queued !== queued) return
      entry.replaceReadOut = 'wait_limit'
      this.startQueued(key, entry, queued)
    })
    return queued.done
  }

  /** Starts the read `waiting` stands for and answers its callers with it. A
   *  start that throws (a signal effect that throws on the state it draws)
   *  still answers them, with what is drawn, and the error goes on. */
  private startQueued<T>(key: string, entry: CacheEntry<T>, waiting: QueuedRead<T>): void {
    entry.queued = null
    let read: Promise<Observed<T>> | null = null
    try {
      read = this.fetch(key, waiting.loader, waiting.opts)
    } finally {
      waiting.answerWith(read ?? Promise.resolve(entry.state.peek()))
    }
  }

  /**
   * Marks all entries subscribed to `topic` as stale without triggering a refetch storm.
   * Mounted views will refresh lazily on their next read or scheduled observation cycle.
   */
  invalidateTopic(topic: string): number {
    const bucket = this.entriesByTopic.get(topic)
    if (!bucket || bucket.size === 0) return 0
    batch(() => {
      for (const entry of bucket) {
        this.markEntryInvalidated(entry)
      }
    })
    return bucket.size
  }

  /**
   * Coalesced multi-topic invalidation for SSE frame bursts: deduplicates entries
   * subscribed to overlapping topics so each entry bumps `invalidationGen` once and
   * all stale transitions flush inside a single Preact `batch()`.
   */
  invalidateTopics(topics: Iterable<string>, onlyAddedTo?: string): number {
    // Most bursts have no extension. Avoid another set or pass on that path.
    const recheck = onlyAddedTo === undefined ? null : new Set<CacheEntry<unknown>>()
    let singleBucket: Set<CacheEntry<unknown>> | null = null
    let matched: Set<CacheEntry<unknown>> | null = null
    for (const topic of topics) {
      const bucket = this.entriesByTopic.get(topic)
      if (!bucket || bucket.size === 0) continue
      if (recheck && topic !== onlyAddedTo) for (const entry of bucket) recheck.add(entry)
      if (singleBucket === null && matched === null) {
        singleBucket = bucket
      } else {
        if (matched === null) {
          matched = new Set(singleBucket!)
          singleBucket = null
        }
        for (const entry of bucket) {
          matched.add(entry)
        }
      }
    }
    const target = matched ?? singleBucket
    if (!target || target.size === 0) return 0
    batch(() => {
      for (const entry of target) {
        this.markEntryInvalidated(entry, recheck !== null && !recheck.has(entry))
      }
    })
    return target.size
  }

  invalidateKey(key: string): boolean {
    const entry = this.entries.get(key)
    if (!entry) return false
    this.markEntryInvalidated(entry)
    return true
  }

  invalidateAll(): number {
    if (this.entries.size === 0) return 0
    let count = 0
    batch(() => {
      for (const entry of this.entries.values()) {
        this.markEntryInvalidated(entry)
        // The change stream calls this when a view may have missed a change
        // (a reconnect, a stream that started over, a resync): a read out may
        // have gone with the old connection, so the next read does not wait
        // for it.
        entry.replaceReadOut = 'views_may_be_behind'
        count += 1
      }
    })
    return count
  }

  private clearEntry(entry: CacheEntry<unknown>): void {
    const dropped = entry.queued
    entry.abortController?.abort('cache_cleared')
    entry.abortController = null
    entry.inFlight = null
    entry.queued = null
    entry.replaceReadOut = null
    entry.updatedAt = 0
    entry.readStartedAt = 0
    entry.epoch = null
    entry.callerScope = null
    entry.observedAt = null
    entry.denied = null
    entry.frameRevision = 0
    entry.invalidated = true
    entry.invalidationGen += 1
    entry.recheckGen = entry.invalidationGen
    try {
      batch(() => {
        entry.kept.value = null
        if (entry.state.peek().kind !== 'loading') entry.state.value = observedLoading()
      })
    } finally {
      // The callers of the dropped read are answered even when drawing the
      // cleared state throws.
      dropped?.answerWith(Promise.resolve(entry.state.peek()))
    }
  }

  clearKey(key: string): void {
    const entry = this.entries.get(key)
    if (entry) this.clearEntry(entry)
  }

  clearAll(): void {
    if (this.entries.size === 0) return
    batch(() => {
      for (const entry of this.entries.values()) this.clearEntry(entry)
    })
  }

  size(): number {
    return this.entries.size
  }

  dispose(): void {
    this.clearAll()
    for (const unsub of this.unsubs) unsub()
    this.unsubs.length = 0
    this.entries.clear()
    this.entriesByTopic.clear()
  }
}

export const resourceCache = new ResourceCache()
