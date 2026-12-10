/**
 * The Goals tab's reads (`goals-tab-reads.ts`).
 *
 * The event that opens the tab starts them: a pointer or focus on its link,
 * the click, a route that names it. The tab's code is fetched by the same
 * event, so neither waits for the other.
 *
 * - The Goal list is one Relay query. Its answer lives in the Relay store and
 *   the tab reads it there through a preloaded query reference.
 * - `resourceCache` holds no Goal data. Under `goalListKey` it records that
 *   the store was answered, when, and whether a change has made that answer
 *   stale. Its TTL, in-flight joining and topic invalidation are unchanged.
 * - The verification list is a REST read kept in `resourceCache`.
 */

import { useLayoutEffect } from 'react'
import { loadQuery, type PreloadedQuery } from 'react-relay'
import { createOperationDescriptor, getRequest, type Environment } from 'relay-runtime'
import { signal } from '@preact/signals-react'
import goalsTabGoalsQueryNode, {
  type GoalsTabGoalsQuery,
} from '../../__generated__/GoalsTabGoalsQuery.graphql'
import { WORK_READ_COALESCE_MS } from '../../config/constants'
import {
  authSession, canAccessMemberWorkspace, currentSessionEpoch, isEpochCurrent, isSharedWorkspaceReadOnly,
  sessionEpoch, type AuthSession,
} from '../../core/auth'
import {
  extractObserverTopics, subscribeObserverFrames, subscribeObserverReconnect, subscribeObserverResync,
} from '../../core/observer'
import { fetchRelayQuery, getRelayEnvironment } from '../../core/relay-environment'
import { resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import { apiGet, type ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { relayGoalStoreUnavailableError } from './planning-relay'
import {
  asNonEmptyString,
  asSafeInt,
  decodeVerificationRequestItem,
  isRecord,
  type VerificationRequestItem,
  type WorkspaceViewProps,
} from './types'

export const goalListKey = 'work:goals:list'
export const verificationListKey = 'work:goals:verification'
export const goalTopics: readonly string[] = ['goal', 'goals', 'goal_updated', 'planning']
const verificationTopics: readonly string[] = ['verification', 'verification_requests', 'backlog', 'task', 'tasks']
/** How long an answer is taken as current when nothing has invalidated it. */
const READ_TTL_MS = 10_000

export type GoalsTabQueryRef = PreloadedQuery<GoalsTabGoalsQuery>
export type GoalsAnswer = GoalsTabGoalsQuery['response']['goals']

/** The tab's query as the Relay store is asked about it. */
export const goalsTabOperation = createOperationDescriptor(getRequest(goalsTabGoalsQueryNode), {})

/** What `resourceCache` keeps for the Goal list: which Relay store its answer was written to. */
export interface GoalsQueryAnswer {
  readonly environment: Environment
}

export interface VerificationListRead {
  readonly rows: readonly VerificationRequestItem[]
  readonly incomplete: boolean
  readonly recovery: string | null
}

export type GoalsTabProps = WorkspaceViewProps & { readonly queryRef: GoalsTabQueryRef }

/**
 * The query reference of one Relay environment. It retains the query from
 * before the first read, so the answer stays in the store while the tab is
 * closed. `answered` says the store holds an answer for it.
 */
type GoalsQueryPreparation =
  | { readonly kind: 'unprepared' }
  | { readonly kind: 'awaiting_answer'; readonly environment: Environment; readonly queryRef: GoalsTabQueryRef }
  | { readonly kind: 'answered'; readonly environment: Environment; readonly queryRef: GoalsTabQueryRef }

type PreparedGoalsQuery = Exclude<GoalsQueryPreparation, { readonly kind: 'unprepared' }>

const goalsQueryPreparation = signal<GoalsQueryPreparation>({ kind: 'unprepared' })

/** A read that did not answer, as `resourceCache` records it. */
export type UnansweredRead = Extract<Observed<GoalsQueryAnswer>, { readonly kind: 'failed' | 'absent' | 'unreported' }>

/**
 * What the tab can show when it is open.
 * - `reading`: no answer yet. `firstRead` says whether a read is out, so that
 *   one that does not answer can be asked for again.
 * - `not_permitted`: the signed-in session may not read the member workspace.
 * - `unreadable`: the first read did not answer.
 * - `readable`: the store holds an answer, current or not.
 */
export type GoalsTabOpening =
  | { readonly kind: 'reading'; readonly firstRead: 'not_started' | 'out' }
  | { readonly kind: 'not_permitted' }
  | { readonly kind: 'unreadable'; readonly read: UnansweredRead }
  | { readonly kind: 'readable'; readonly environment: Environment; readonly queryRef: GoalsTabQueryRef }

// A reference belongs to one session epoch's Relay store. Once the epoch has
// moved on nothing reads that store again, so the reference lets it go.
sessionEpoch.subscribe(() => {
  const current = goalsQueryPreparation.peek()
  if (current.kind === 'unprepared' || current.environment === getRelayEnvironment()) return
  current.queryRef.dispose()
  goalsQueryPreparation.value = { kind: 'unprepared' }
})

export function unreadableGoalsAnswer(code: string, message: string, cause?: unknown): ApiError {
  return cause === undefined
    ? { kind: 'decode', status: 200, code, message, retryable: false }
    : { kind: 'decode', status: 200, code, message, retryable: false, cause }
}

/** An answer that holds a Goal list. */
export type GoalsAnswerWithList = Extract<
  GoalsAnswer,
  { readonly __typename: 'GoalsSnapshot' | 'GoalTaskLinksUnavailable' }
>
export type GoalsAnswerWithoutList = Exclude<GoalsAnswer, GoalsAnswerWithList>

/**
 * Whether the answer is one of the two members that hold a list. The name is
 * tested as it arrives: the generated type calls a member this build's query
 * does not name '%other', but at run time that member comes under its own
 * name, so no `case` can name it and it is whatever is not one of these two.
 */
export function goalsAnswerHoldsList(answer: GoalsAnswer): answer is GoalsAnswerWithList {
  return answer.__typename === 'GoalsSnapshot' || answer.__typename === 'GoalTaskLinksUnavailable'
}

/** Why an answer without a list has none. */
export function goalsAnswerWithoutListError(answer: GoalsAnswerWithoutList): ApiError {
  switch (answer.__typename) {
    case 'GoalStoreUnavailable': {
      const cause = relayGoalStoreUnavailableError(answer)
      return unreadableGoalsAnswer('goal_store_unavailable', cause.message, cause)
    }
    case 'ApprovalQueueUnavailable':
      return unreadableGoalsAnswer('approval_queue_unavailable', `${answer.title}: ${answer.operatorDetail}`)
    // A member this build does not know. For the compiler only '%other' is
    // left here, so a member the query names later needs a case above; at run
    // time the value is that member's own name.
    default: {
      const unnamedMember: '%other' = answer.__typename
      return unreadableGoalsAnswer('invalid_goals_union', '응답에서 목표 목록을 확인할 수 없습니다.', {
        typename: unnamedMember,
      })
    }
  }
}

/**
 * How `resourceCache` records an answer. One without a Goal list is in the
 * store, but it is recorded as a read that failed, so the next opening reads
 * again where a current list would be kept for its TTL.
 */
function recordGoalsAnswer(answer: GoalsAnswer, environment: Environment): Result<GoalsQueryAnswer, ApiError> {
  return goalsAnswerHoldsList(answer) ? ok({ environment }) : err(goalsAnswerWithoutListError(answer))
}

function prepareGoalsQuery(): PreparedGoalsQuery {
  const environment = getRelayEnvironment()
  const current = goalsQueryPreparation.peek()
  if (current.kind !== 'unprepared') {
    if (current.environment === environment) return current
    current.queryRef.dispose()
  }
  // `store-only`: the reference retains the query and reads the store. The
  // network read is `readGoalsIntoStore`, so `resourceCache` sees it end.
  const queryRef = loadQuery<GoalsTabGoalsQuery>(environment, goalsTabGoalsQueryNode, {}, { fetchPolicy: 'store-only' })
  const prepared: PreparedGoalsQuery = { kind: 'awaiting_answer', environment, queryRef }
  goalsQueryPreparation.value = prepared
  return prepared
}

async function readGoalsIntoStore(
  environment: Environment,
  signal: AbortSignal,
): Promise<Result<GoalsQueryAnswer, ApiError>> {
  const res = await fetchRelayQuery<GoalsTabGoalsQuery>(goalsTabGoalsQueryNode, {}, { signal, environment })
  if (!res.ok) return res
  const current = goalsQueryPreparation.peek()
  if (current.kind === 'awaiting_answer' && current.environment === environment) {
    goalsQueryPreparation.value = { kind: 'answered', environment, queryRef: current.queryRef }
  }
  return recordGoalsAnswer(res.value.goals, environment)
}

export function refreshGoalList(reason: FetchReason): Promise<Observed<GoalsQueryAnswer>> {
  const prepared = prepareGoalsQuery()
  // An answer recorded for another store says nothing about this one, and
  // within its TTL it would be kept in place of a read.
  const recorded = resourceCache.peek<GoalsQueryAnswer>(goalListKey)
  if (recorded !== undefined && recorded.kind === 'value' && recorded.data.environment !== prepared.environment) {
    resourceCache.clearKey(goalListKey)
  }
  return resourceCache.fetch<GoalsQueryAnswer>(
    goalListKey,
    (signal) => readGoalsIntoStore(prepared.environment, signal),
    { ttlMs: READ_TTL_MS, topics: goalTopics, reason },
  )
}

function decodeVerificationList(raw: unknown): VerificationListRead {
  if (!isRecord(raw)) throw new Error('검증 목록 응답 형식이 잘못되었습니다.')
  if (raw.backlog_error !== undefined && raw.backlog_error !== null) {
    throw new Error(asNonEmptyString(raw.backlog_error) ?? 'Task 대기열을 읽지 못했습니다.')
  }
  if (!Array.isArray(raw.requests)) throw new Error('응답에서 검증 목록을 확인할 수 없습니다.')
  const items: VerificationRequestItem[] = []
  for (const row of raw.requests) {
    const item = decodeVerificationRequestItem(row)
    if (item !== null) items.push(item)
  }
  return {
    rows: items,
    incomplete: raw.truncated === true
      || (asSafeInt(raw.awaiting_unresolved_total) ?? 0) > 0
      || (asSafeInt(raw.unreadable_total) ?? 0) > 0
      || items.length < raw.requests.length,
    recovery: asNonEmptyString(raw.backlog_recovery),
  }
}

export function refreshVerificationList(reason: FetchReason): Promise<unknown> {
  if (isSharedWorkspaceReadOnly(authSession.peek())) return Promise.resolve()
  return resourceCache.fetch<VerificationListRead>(verificationListKey, (signal) =>
    apiGet('/api/v1/verification/requests?view=awaiting&limit=50&offset=0', { signal, decode: decodeVerificationList }),
  { ttlMs: READ_TTL_MS, topics: verificationTopics, reason })
}

/**
 * Starts both reads together. The promise ends when both have ended. A
 * session that may not read the member workspace starts neither.
 */
export function startGoalsTabReads(reason: FetchReason): Promise<unknown> {
  if (!canAccessMemberWorkspace(authSession.peek())) return Promise.resolve()
  return Promise.all([refreshGoalList(reason), refreshVerificationList(reason)])
}

let openGoalsTabs = 0

/**
 * The reads of the event that opens the tab. An open tab keeps its own reads
 * current, and a reread marks its answer stale while it is out: a pointer
 * crossing the link of the open tab starts none.
 */
export function preloadGoalsTabReads(): void {
  if (openGoalsTabs > 0) return
  void startGoalsTabReads('route')
}

function coalescedRead(key: string, epoch: number, refresh: (reason: FetchReason) => Promise<unknown>) {
  let active = true
  let queued = false
  let lastNotice: number | undefined
  let timer: ReturnType<typeof setTimeout> | undefined

  function read() {
    timer = undefined
    if (active && isEpochCurrent(epoch)) void refresh('sse')
  }

  return {
    schedule() {
      if (!active || !isEpochCurrent(epoch)) return
      const now = performance.now()
      const idle = lastNotice === undefined || now - lastNotice >= WORK_READ_COALESCE_MS
      lastNotice = now
      if (queued || timer !== undefined) return
      queued = true
      // The Observer invalidates a whole burst before delivering its frames.
      queueMicrotask(() => {
        queued = false
        if (!active || !isEpochCurrent(epoch)) return
        if (idle && resourceCache.peek(key)?.kind === 'value' && !resourceCache.isFetching(key)) {
          read()
          return
        }
        // A burst keeps the window anchored to its first pending change, so a
        // slow read can settle before the next one replaces it.
        timer = setTimeout(read, WORK_READ_COALESCE_MS)
      })
    },
    cancel() {
      active = false
      clearTimeout(timer)
    },
  }
}

/**
 * The store has no answer yet: the first read is out, or it did not answer.
 * A `value` here was recorded for another store; the next read replaces it.
 */
function openingBeforeAnswer(recorded: Observed<GoalsQueryAnswer>): GoalsTabOpening {
  switch (recorded.kind) {
    case 'loading':
    case 'value':
      return { kind: 'reading', firstRead: 'out' }
    case 'failed':
    case 'absent':
    case 'unreported':
      return { kind: 'unreadable', read: recorded }
  }
}

function goalsTabOpening(
  session: AuthSession,
  environment: Environment,
  preparation: GoalsQueryPreparation,
  recorded: Observed<GoalsQueryAnswer>,
): GoalsTabOpening {
  if (!canAccessMemberWorkspace(session)) {
    return session.kind === 'signed_in' ? { kind: 'not_permitted' } : { kind: 'reading', firstRead: 'not_started' }
  }
  switch (preparation.kind) {
    case 'unprepared':
      return { kind: 'reading', firstRead: 'not_started' }
    case 'awaiting_answer':
    case 'answered':
      // A reference prepared on an earlier epoch's store is not read.
      if (preparation.environment !== environment) return { kind: 'reading', firstRead: 'not_started' }
      // Once the store holds an answer the tab stays up whatever a later read
      // does: it shows that answer and says what became of the reread.
      return preparation.kind === 'answered'
        ? { kind: 'readable', environment: preparation.environment, queryRef: preparation.queryRef }
        : openingBeforeAnswer(recorded)
  }
}

/**
 * Keeps the tab's reads current while the tab is open, and says what the tab
 * can show. It runs above the tab's code, so a change that arrives during the
 * first read, or before that code has loaded, still causes a reread.
 */
export function useGoalsTabReads(): GoalsTabOpening {
  const epoch = currentSessionEpoch()
  const session = authSession.value
  const canReadMember = canAccessMemberWorkspace(session)
  const preparation = goalsQueryPreparation.value
  const recorded = resourceCache.observe<GoalsQueryAnswer>(goalListKey).value

  useLayoutEffect(() => {
    if (!canReadMember) return undefined
    openGoalsTabs += 1
    const goalUpdates = coalescedRead(goalListKey, epoch, refreshGoalList)
    const verificationUpdates = coalescedRead(verificationListKey, epoch, refreshVerificationList)
    const refreshBoth = () => {
      goalUpdates.schedule()
      verificationUpdates.schedule()
    }
    const invalidateReads = () => {
      if (!isEpochCurrent(epoch)) return
      resourceCache.invalidateKey(goalListKey)
      resourceCache.invalidateKey(verificationListKey)
    }
    const unsubscribe = subscribeObserverFrames((frame) => {
      const topics = extractObserverTopics(frame)
      if (topics.some((topic) => goalTopics.includes(topic))) goalUpdates.schedule()
      if (topics.some((topic) => verificationTopics.includes(topic))) verificationUpdates.schedule()
    })
    const unsubscribeReconnect = subscribeObserverReconnect(refreshBoth)
    const unsubscribeResync = subscribeObserverResync((reason) => {
      invalidateReads()
      if (reason === 'observer_resync_required') refreshBoth()
    })
    // Observe changes before starting the reads they can invalidate. A read
    // the opening event already started is joined or, within its TTL, kept.
    if (isEpochCurrent(epoch)) void startGoalsTabReads('mount')
    return () => {
      openGoalsTabs -= 1
      unsubscribe()
      unsubscribeReconnect()
      unsubscribeResync()
      goalUpdates.cancel()
      verificationUpdates.cancel()
    }
  }, [epoch, canReadMember])

  return goalsTabOpening(session, getRelayEnvironment(), preparation, recorded)
}
