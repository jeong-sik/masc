/**
 * A read whose answer lives in the Relay store (`relay-store-read.ts`).
 *
 * The shape of `workspaces/work/goals-tab-reads.ts`, written once for reads
 * that need nothing beyond the answer and its upkeep.
 *
 * - `loadQuery(..., { fetchPolicy: 'store-only' })` retains the query and
 *   reads the store. It starts no network read.
 * - The network read is `fetchRelayQuery`, called inside `resourceCache.fetch`,
 *   so the cache sees where it ends. `resourceCache` holds no data of the
 *   read: under the key it records that the store was answered, when, and
 *   whether a change has made that answer stale. The TTL, joining a read that
 *   is out, topic invalidation and the one read that waits behind a read a
 *   change made stale are its rules.
 * - This module is the one owner of a query reference. It lets the reference
 *   go when the session epoch moves on.
 * - A view asks `useStoreRead` what it can show. The answer comes from the
 *   preparation, the cache record and what the store holds, and a view keeps
 *   no flag of its own about a read, so one that mounts after a read has
 *   ended and one that was there from the start agree on what is happening.
 * - The store can hold only part of an answer: another query writes the same
 *   records with fewer fields. Such an answer is not drawn; it is read again.
 */

import { useEffect } from 'react'
import { loadQuery, type PreloadedQuery } from 'react-relay'
import {
  createOperationDescriptor,
  getRequest,
  type ConcreteRequest,
  type Environment,
  type OperationDescriptor,
  type OperationType,
} from 'relay-runtime'
import { signal, type ReadonlySignal } from '@preact/signals-react'
import { DEFAULT_GET_TIMEOUT_MS } from '../config/constants'
import { ok, type Result } from '../lib/result'
import { authSession, canAccessMemberWorkspace, sessionEpoch } from './auth'
import { fetchRelayQuery, getRelayEnvironment, type FetchRelayQueryOptions } from './relay-environment'
import { resourceCache, type CacheFetchOptions, type FetchReason, type Observed } from './resource-cache'
import type { ApiError } from './transport'

/**
 * The query reference of one Relay environment. It retains the query from
 * before the first read, so the answer stays in the store while no view is
 * open. `answered` says the store holds an answer for it.
 */
export type StoreReadPreparation<Q extends OperationType> =
  | { readonly kind: 'unprepared' }
  | { readonly kind: 'awaiting_answer'; readonly environment: Environment; readonly queryRef: PreloadedQuery<Q> }
  | { readonly kind: 'answered'; readonly environment: Environment; readonly queryRef: PreloadedQuery<Q> }

type PreparedStoreRead<Q extends OperationType> = Exclude<StoreReadPreparation<Q>, { readonly kind: 'unprepared' }>

/** What `resourceCache` keeps for a read: which Relay store its answer was written to. */
export interface StoreReadReceipt {
  readonly environment: Environment
}

/** Capture only the evidence of a live read. Changes to the normalized
 * store from other reads or local updaters cannot satisfy this check. */
export type CheckStoreAnswer = (answer: unknown) => () => void

export function fetchStoreReceipt<T extends StoreReadReceipt>(
  key: string,
  load: (signal: AbortSignal, observe?: (answer: unknown) => void) => Promise<Result<T, ApiError>>,
  options: CacheFetchOptions<T>,
  begin?: () => CheckStoreAnswer | undefined,
): Promise<Observed<T>> {
  if (!begin) return resourceCache.fetch<T>(key, load, options)
  let received: T | undefined
  let accept: (() => void) | undefined
  return resourceCache.fetch<T>(key, async signal => {
    const check = begin()
    const result = await load(signal, check && (answer => { accept = check(answer) }))
    if (result.ok) received = result.value
    return result
  }, options).then(read => {
    if (read.kind === 'value' && !read.stale && !read.refreshError
      && received === read.data && resourceCache.peek(key) === read) accept?.()
    return read
  })
}

export interface StoreReadSpec<Q extends OperationType> {
  readonly beginCheck?: () => CheckStoreAnswer | undefined
  readonly key: string
  /** The generated artifact of the query. */
  readonly node: ConcreteRequest
  readonly variables: Q['variables']
  readonly ttlMs: number
  readonly topics: readonly string[]
  /** Why an answer is none. The read then fails in those words, and the answer before it stays in the store. */
  readonly refusal?: FetchRelayQueryOptions<Q['response']>['refusal']
}

/** What a view needs of a read to tell one answer from the next and to refuse one. */
export interface StoreReadAnswers {
  /** How many answers the store has received. A view tells a new answer by it. */
  readonly answers: ReadonlySignal<number>
  /**
   * The view cannot draw the answer the store holds. The read records an answer
   * as current, so one that is refused is marked stale and the next opening
   * reads again instead of showing the refusal for the rest of the TTL. A
   * read that is out is left alone: replacing it would only start the same
   * read again, and the view refuses the answer once more each time it is
   * opened, which is when the mark counts.
   */
  refuse(): void
}

export interface StoreRead<Q extends OperationType> extends StoreReadAnswers {
  readonly key: string
  /** The query as the Relay store is asked about it. */
  readonly operation: OperationDescriptor
  readonly preparation: ReadonlySignal<StoreReadPreparation<Q>>
  /**
   * Reads for `reason`. `resourceCache` decides whether that joins a read
   * that is out, waits for it, keeps the answer it has, or starts a read;
   * `manual` always starts one and replaces the read that is out. A read it
   * starts is sent with `fetchImpl`.
   */
  refresh(reason: FetchReason, fetchImpl?: typeof fetch): Promise<Observed<StoreReadReceipt>>
  /** A change has made the answer stale: the next read is not kept by the TTL, and one asked for while a read is out starts when that read ends. */
  invalidate(): void
  /** Release a closed view's answer. A later opening must obtain a new
   * receipt, even when this session still owns the normalized records. */
  forget(): void
}

export function createStoreRead<Q extends OperationType>(spec: StoreReadSpec<Q>): StoreRead<Q> {
  const operation = createOperationDescriptor(getRequest(spec.node), spec.variables)
  const preparation = signal<StoreReadPreparation<Q>>({ kind: 'unprepared' })
  const answers = signal(0)

  // A reference belongs to one session epoch's Relay store. Once the epoch has
  // moved on nothing reads that store again, so the reference lets it go.
  sessionEpoch.subscribe(() => {
    const current = preparation.peek()
    if (current.kind === 'unprepared' || current.environment === getRelayEnvironment()) return
    current.queryRef.dispose()
    preparation.value = { kind: 'unprepared' }
  })

  function prepare(): PreparedStoreRead<Q> {
    const environment = getRelayEnvironment()
    const current = preparation.peek()
    if (current.kind !== 'unprepared') {
      if (current.environment === environment) return current
      current.queryRef.dispose()
    }
    // `store-only`: the reference retains the query and reads the store. The
    // network read is `readIntoStore`, so `resourceCache` sees it end.
    const queryRef = loadQuery<Q>(environment, spec.node, spec.variables, { fetchPolicy: 'store-only' })
    const prepared: PreparedStoreRead<Q> = { kind: 'awaiting_answer', environment, queryRef }
    preparation.value = prepared
    return prepared
  }

  async function readIntoStore(
    environment: Environment,
    abort: AbortSignal,
    fetchImpl: typeof fetch | undefined,
    observeAnswer?: (answer: unknown) => void,
  ): Promise<Result<StoreReadReceipt, ApiError>> {
    const res = await fetchRelayQuery<Q>(spec.node, spec.variables, {
      signal: abort,
      fetchImpl,
      environment,
      timeoutMs: DEFAULT_GET_TIMEOUT_MS,
      refusal: spec.refusal,
      observeAnswer,
    })
    if (!res.ok) return res
    const current = preparation.peek()
    if (!abort.aborted && current.kind === 'awaiting_answer' && current.environment === environment) {
      preparation.value = { kind: 'answered', environment, queryRef: current.queryRef }
    }
    answers.value += 1
    return ok({ environment })
  }

  function refresh(reason: FetchReason, fetchImpl?: typeof fetch): Promise<Observed<StoreReadReceipt>> {
    const prepared = prepare()
    // An answer recorded for another store says nothing about this one, and
    // within its TTL it would be kept in place of a read.
    const recorded = resourceCache.peek<StoreReadReceipt>(spec.key)
    if (recorded !== undefined && recorded.kind === 'value' && recorded.data.environment !== prepared.environment) {
      resourceCache.clearKey(spec.key)
    }
    return fetchStoreReceipt<StoreReadReceipt>(
      spec.key,
      (abort, observe) => readIntoStore(prepared.environment, abort, fetchImpl, observe),
      { ttlMs: spec.ttlMs, topics: spec.topics, reason },
      spec.beginCheck,
    )
  }

  function invalidate(): void {
    resourceCache.invalidateKey(spec.key)
  }

  function refuse(): void {
    if (!resourceCache.isFetching(spec.key)) resourceCache.invalidateKey(spec.key)
  }

  function forget(): void {
    const current = preparation.peek()
    if (current.kind === 'unprepared') return
    resourceCache.clearKey(spec.key)
    current.queryRef.dispose()
    preparation.value = { kind: 'unprepared' }
  }

  return { key: spec.key, operation, preparation, answers, refresh, invalidate, refuse, forget }
}

/** A read that did not answer, as `resourceCache` records it. */
export type UnansweredRead = Extract<
  Observed<StoreReadReceipt>,
  { readonly kind: 'failed' | 'absent' | 'unreported' }
>

/**
 * What a view can show.
 * - `reading`: the store has no answer yet, or only part of one.
 * - `not_permitted`: the signed-in session may not read the member workspace.
 * - `unreadable`: the first read did not answer.
 * - `readable`: the store holds an answer, current or not. `refreshing` says a
 *   newer read is out or about to start, and `refreshError` what became of the
 *   last one that failed, so a failed reread leaves the earlier answer up.
 */
export type StoreReadOpening<Q extends OperationType> =
  | { readonly kind: 'reading' }
  | { readonly kind: 'not_permitted' }
  | { readonly kind: 'unreadable'; readonly read: UnansweredRead }
  | {
      readonly kind: 'readable'
      readonly environment: Environment
      readonly queryRef: PreloadedQuery<Q>
      readonly refreshing: boolean
      readonly refreshError: string | null
    }

function openingBeforeAnswer<Q extends OperationType>(recorded: Observed<StoreReadReceipt>): StoreReadOpening<Q> {
  switch (recorded.kind) {
    // A `value` here was recorded for another store; the next read replaces it.
    case 'loading':
    case 'value':
      return { kind: 'reading' }
    case 'failed':
    case 'absent':
    case 'unreported':
      return { kind: 'unreadable', read: recorded }
  }
}

/** The words of what became of the last read when it did not answer. */
function refreshErrorOf(recorded: Observed<StoreReadReceipt>): string | null {
  switch (recorded.kind) {
    case 'failed':
      return recorded.error.message
    // A read that finds nothing (a 404) is no answer either.
    case 'absent':
    case 'unreported':
      return recorded.reason ?? null
    case 'value':
    case 'loading':
      return null
  }
}

/** What a read's signals and the store say, taken together so a view and its effect agree. */
interface StoreReadState<Q extends OperationType> {
  readonly environment: Environment
  readonly preparation: StoreReadPreparation<Q>
  readonly recorded: Observed<StoreReadReceipt>
  /**
   * The store holds an answer for this read, but only part of it: another
   * query wrote the same records with fewer fields, and a field this read
   * selects is not there. A view that drew it would read `undefined`.
   */
  readonly incomplete: boolean
}

/**
 * Reads the signals of a read, so the component that calls it follows them.
 * `null` for a session that may not read the member workspace.
 */
function readStoreState<Q extends OperationType>(read: StoreRead<Q>): StoreReadState<Q> | null {
  // The epoch is read as a signal: the environment changes with it.
  void sessionEpoch.value
  if (!canAccessMemberWorkspace(authSession.value)) return null
  const environment = getRelayEnvironment()
  const preparation = read.preparation.value
  const recorded = resourceCache.observe<StoreReadReceipt>(read.key).value
  const answered = preparation.kind === 'answered' && preparation.environment === environment
  return {
    environment,
    preparation,
    recorded,
    incomplete: answered && environment.check(read.operation).status === 'missing',
  }
}

function openingOf<Q extends OperationType>(state: StoreReadState<Q> | null): StoreReadOpening<Q> {
  if (state === null) return { kind: 'not_permitted' }
  const { environment, preparation, recorded, incomplete } = state
  if (preparation.kind !== 'answered' || preparation.environment !== environment || incomplete) {
    return openingBeforeAnswer(recorded)
  }
  return {
    kind: 'readable',
    environment: preparation.environment,
    queryRef: preparation.queryRef,
    refreshing: recorded.kind === 'loading' || (recorded.kind === 'value' && recorded.stale),
    refreshError: refreshErrorOf(recorded),
  }
}

/**
 * The root of the answer, for a component that draws several reads at once:
 * `useFragment` takes it, and takes `null` while there is no answer, where
 * `usePreloadedQuery` needs a component of its own. The query of such a read
 * is one fragment on `Query`, so the root points at the store and holds no
 * data.
 */
export function answerRoot<Q extends OperationType>(
  read: StoreRead<Q>,
  opening: StoreReadOpening<Q>,
): Q['response'] | null {
  return opening.kind === 'readable' ? opening.environment.lookup(read.operation.fragment).data : null
}

/** Reads the signals of a read, so the component that calls it follows them. */
export function storeReadOpening<Q extends OperationType>(read: StoreRead<Q>): StoreReadOpening<Q> {
  return openingOf(readStoreState(read))
}

/**
 * `storeReadOpening` for the view that owns the read: it also reads when it
 * mounts. A read the opening event already started is joined or, within its
 * TTL, kept. A store that holds only part of the answer is read again at the
 * moment it turns out so, once: a read that is out brings a whole answer
 * itself, and `incomplete` is a boolean, so a store that stays partial does
 * not read again and again.
 */
export function useStoreRead<Q extends OperationType>(read: StoreRead<Q>): StoreReadOpening<Q> {
  const state = readStoreState(read)
  const epoch = sessionEpoch.value
  const permitted = state !== null
  const incomplete = state !== null && state.incomplete
  useEffect(() => {
    if (!permitted) return
    if (incomplete) read.refuse()
    void read.refresh('mount')
  }, [read, epoch, permitted, incomplete])
  return openingOf(state)
}
