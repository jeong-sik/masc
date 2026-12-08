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
 *   is out, topic invalidation and replacing an invalidated read are its rules.
 * - This module is the one owner of a query reference. It lets the reference
 *   go when the session epoch moves on.
 * - A view asks `useStoreRead` what it can show. The answer comes from the
 *   preparation and the cache record alone, and a view keeps no flag of its
 *   own about a read, so one that mounts after a read has ended and one that
 *   was there from the start agree on what is happening.
 */

import { Component, createElement, useEffect, type ReactNode } from 'react'
import { loadQuery, type PreloadedQuery } from 'react-relay'
import type { ConcreteRequest, Environment, OperationType } from 'relay-runtime'
import { signal, type ReadonlySignal } from '@preact/signals-react'
import { DEFAULT_GET_TIMEOUT_MS } from '../config/constants'
import { err, ok, type Result } from '../lib/result'
import { authSession, canAccessMemberWorkspace, sessionEpoch } from './auth'
import { fetchRelayQuery, getRelayEnvironment } from './relay-environment'
import { resourceCache, type FetchReason, type Observed } from './resource-cache'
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

export interface StoreReadSpec<Q extends OperationType> {
  readonly key: string
  /** The generated artifact of the query. */
  readonly node: ConcreteRequest
  readonly variables: Q['variables']
  readonly ttlMs: number
  readonly topics: readonly string[]
  readonly retainOnRetryableError?: boolean
  /**
   * The failure to record for an answer the view cannot show, or `null` for
   * one it can. The answer is in the store either way, but one recorded as
   * a failure is read again by the next opening where a good one would be
   * kept for its TTL.
   */
  readonly unreadable?: (environment: Environment, response: Q['response']) => ApiError | null
}

/** What a view needs of a read to tell one answer from the next and to refuse one. */
export interface StoreReadAnswers {
  /** How many answers the store has received. A view tells a new answer by it. */
  readonly answers: ReadonlySignal<number>
  /**
   * The view cannot draw the answer the store holds. The read records an answer
   * as current, so one that is refused is marked stale and the next opening
   * reads again instead of showing the refusal for the rest of the TTL. A
   * read that is out is left alone, and the mark is made when it has ended:
   * replacing it would only start the same read again.
   */
  refuse(): void
}

export interface StoreRead<Q extends OperationType> extends StoreReadAnswers {
  readonly key: string
  readonly preparation: ReadonlySignal<StoreReadPreparation<Q>>
  /**
   * Reads for `reason`. `resourceCache` decides whether that joins a read
   * that is out, keeps the answer it has, or starts a read; `manual` always
   * starts one and replaces the read that is out.
   */
  refresh(reason: FetchReason): Promise<Observed<StoreReadReceipt>>
  /** A change has made the answer stale: the next read is not kept by the TTL, and one that is out is replaced. */
  invalidate(): void
}

export function createStoreRead<Q extends OperationType>(spec: StoreReadSpec<Q>): StoreRead<Q> {
  const preparation = signal<StoreReadPreparation<Q>>({ kind: 'unprepared' })
  const answers = signal(0)
  // The answer, by its count, that a view last refused to draw.
  let refused: number | null = null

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
  ): Promise<Result<StoreReadReceipt, ApiError>> {
    const res = await fetchRelayQuery<Q>(spec.node, spec.variables, {
      signal: abort,
      environment,
      timeoutMs: DEFAULT_GET_TIMEOUT_MS,
    })
    if (!res.ok) return res
    const current = preparation.peek()
    if (current.kind === 'awaiting_answer' && current.environment === environment) {
      preparation.value = { kind: 'answered', environment, queryRef: current.queryRef }
    }
    answers.value += 1
    const unreadable = spec.unreadable === undefined ? null : spec.unreadable(environment, res.value)
    return unreadable === null ? ok({ environment }) : err(unreadable)
  }

  function refresh(reason: FetchReason): Promise<Observed<StoreReadReceipt>> {
    const prepared = prepare()
    // An answer recorded for another store says nothing about this one, and
    // within its TTL it would be kept in place of a read.
    const recorded = resourceCache.peek<StoreReadReceipt>(spec.key)
    if (recorded !== undefined && recorded.kind === 'value' && recorded.data.environment !== prepared.environment) {
      resourceCache.clearKey(spec.key)
    }
    return resourceCache
      .fetch<StoreReadReceipt>(
        spec.key,
        (abort) => readIntoStore(prepared.environment, abort),
        {
          ttlMs: spec.ttlMs,
          topics: spec.topics,
          reason,
          retainOnRetryableError: spec.retainOnRetryableError === true,
        },
      )
      .then((observed) => {
        // The answer was refused while this read was out, or this read brought
        // the same answer again: either way the cache has just recorded it as
        // current.
        if (refused === answers.peek()) resourceCache.invalidateKey(spec.key)
        return observed
      })
  }

  function invalidate(): void {
    resourceCache.invalidateKey(spec.key)
  }

  function refuse(): void {
    refused = answers.peek()
    if (!resourceCache.isFetching(spec.key)) resourceCache.invalidateKey(spec.key)
  }

  return { key: spec.key, preparation, answers, refresh, invalidate, refuse }
}

/** A read that did not answer, as `resourceCache` records it. */
export type UnansweredRead = Extract<
  Observed<StoreReadReceipt>,
  { readonly kind: 'failed' | 'absent' | 'unreported' }
>

/**
 * What a view can show.
 * - `reading`: the store has no answer yet.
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
      readonly refreshError: ApiError | null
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

function refreshErrorOf(recorded: Observed<StoreReadReceipt>): ApiError | null {
  switch (recorded.kind) {
    case 'failed':
      return recorded.error
    case 'value':
      return recorded.refreshError ?? null
    case 'loading':
    case 'absent':
    case 'unreported':
      return null
  }
}

/** Reads the signals of a read, so the component that calls it follows them. */
export function storeReadOpening<Q extends OperationType>(read: StoreRead<Q>): StoreReadOpening<Q> {
  // The epoch is read as a signal: the environment changes with it.
  void sessionEpoch.value
  if (!canAccessMemberWorkspace(authSession.value)) return { kind: 'not_permitted' }
  const environment = getRelayEnvironment()
  const preparation = read.preparation.value
  const recorded = resourceCache.observe<StoreReadReceipt>(read.key).value
  if (preparation.kind !== 'answered' || preparation.environment !== environment) {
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
 * `storeReadOpening` for the view that owns the read: it also reads when it
 * mounts. A read the opening event already started is joined or, within its
 * TTL, kept.
 */
export function useStoreRead<Q extends OperationType>(read: StoreRead<Q>): StoreReadOpening<Q> {
  const opening = storeReadOpening(read)
  const epoch = sessionEpoch.value
  const permitted = opening.kind !== 'not_permitted'
  useEffect(() => {
    if (permitted) void read.refresh('mount')
  }, [read, epoch, permitted])
  return opening
}

/** The words of a failure to draw an answer that is in the store. */
function failureReason(error: unknown, unnamed: string): string {
  return error instanceof Error && error.message.trim().length > 0 ? error.message : unnamed
}

interface RefusalBoundaryProps {
  /** `StoreRead.answers`: a refusal to draw one answer is not held against the next. */
  readonly answer: number
  /** What a refusal is called when it carries no message. */
  readonly unnamed: string
  readonly onRefusal: (reason: string) => void
  readonly fallback: (reason: string) => ReactNode
  readonly children: ReactNode
}

interface RefusalBoundaryState {
  /** What was thrown while drawing the answer; `null` while it draws. */
  readonly failure: { readonly error: unknown } | null
  readonly answer: number
}

class RefusalBoundary extends Component<RefusalBoundaryProps, RefusalBoundaryState> {
  constructor(props: RefusalBoundaryProps) {
    super(props)
    this.state = { failure: null, answer: props.answer }
  }

  static getDerivedStateFromError(error: unknown): Pick<RefusalBoundaryState, 'failure'> {
    return { failure: { error } }
  }

  static getDerivedStateFromProps(
    props: RefusalBoundaryProps,
    state: RefusalBoundaryState,
  ): RefusalBoundaryState | null {
    return props.answer === state.answer ? null : { failure: null, answer: props.answer }
  }

  override componentDidCatch(error: unknown) {
    this.props.onRefusal(failureReason(error, this.props.unnamed))
  }

  override render() {
    const { failure } = this.state
    if (failure === null) return this.props.children
    return this.props.fallback(failureReason(failure.error, this.props.unnamed))
  }
}

/**
 * Catches an answer the view refuses to draw (an enum value this build does
 * not know). The refusal stands until the store receives another answer.
 *
 * The read records such an answer as current, so within its TTL the next
 * opening would read nothing and show the refusal again. A refused answer
 * is therefore marked stale (`StoreReadAnswers.refuse`). A read that brings
 * the same answer records it as current once more and Relay hands the view
 * the same object, so the mark is made each time the view refuses it, not
 * each time the answer changes.
 */
export function StoreReadBoundary(props: {
  readonly read: StoreReadAnswers
  /** What a refusal is called when it carries no message. */
  readonly unnamed: string
  readonly onError?: (reason: string) => void
  readonly fallback: (reason: string) => ReactNode
  readonly children: ReactNode
}) {
  const { read, unnamed, onError, fallback, children } = props
  return createElement(RefusalBoundary, {
    answer: read.answers.value,
    unnamed,
    onRefusal: (reason: string) => {
      read.refuse()
      onError?.(reason)
    },
    fallback,
    children,
  })
}
