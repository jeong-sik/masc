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
 * - The verification list is a Relay query kept in `resourceCache`.
 * - The detail of the goal the tab selects shows the workspace's published
 *   materials. The event starts that read too, and the detail joins it
 *   (`workspace-materials-preload.ts`).
 */

import { useLayoutEffect } from 'react'
import { loadQuery, type PreloadedQuery } from 'react-relay'
import { createOperationDescriptor, getRequest, graphql, type Environment } from 'relay-runtime'
import { signal } from '@preact/signals-react'
import goalsTabGoalsQueryNode, {
  type GoalsTabGoalsQuery,
} from '../../__generated__/GoalsTabGoalsQuery.graphql'
import type { GoalsTabReadsVerificationRequestsQuery } from '../../__generated__/GoalsTabReadsVerificationRequestsQuery.graphql'
import { relayGoalStoreUnavailableError } from '../../api/dashboard-goals'
import { WORK_READ_COALESCE_MS } from '../../config/constants'
import {
  authSession, canAccessMemberWorkspace, currentSessionEpoch, isEpochCurrent, isSharedWorkspaceReadOnly,
  sessionEpoch, type AuthSession,
} from '../../core/auth'
import { followReads, noticeNamesFor, type ServerRead } from '../../core/observer-notice'
import { fetchRelayQuery, getRelayEnvironment } from '../../core/relay-environment'
import type { StoreReadReceipt } from '../../core/relay-store-read'
import { resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import type { ReviewObservation } from '../../lib/review-observation'
import { inboxGoalsRead } from './inbox-goals'
import { preloadWorkspaceMaterials } from './workspace-materials-preload'
import { type VerificationLines, type VerificationRequestItem, type WorkspaceViewProps } from './types'
import { asNonEmptyString, asSafeInt, asString } from '../../lib/json-coerce'
import { decodeFailed } from '../../core/transport'

export const goalListKey = 'work:goals:list'
export const verificationListKey = 'work:goals:verification'
/** `Query.planning`: the Goal projection. */
const GOAL_READS: readonly ServerRead[] = ['goals']
const VERIFICATION_READS: readonly ServerRead[] = ['verification_requests']
/** Each list's cache topics: the notices that name its read, and the name this dashboard's own writes
 *  invalidate (`goals`, `verification`). */
const goalTopics: readonly string[] = ['goals', ...noticeNamesFor(GOAL_READS)]
const verificationTopics: readonly string[] = ['verification', ...noticeNamesFor(VERIFICATION_READS)]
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
    ? decodeFailed(message, code)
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

const goalsTabReadsVerificationRequestsQuery = graphql`
  query GoalsTabReadsVerificationRequestsQuery {
    verificationRequests(view: AWAITING, limit: 50, offset: 0) {
      truncated
      backlogError
      backlogRecovery
      awaitingUnresolvedTotal
      unreadableTotal
      requests {
        requestId
        taskId
        taskTitle
        createdAt
        submittedBy
        completionContract
        requiredArtifacts
        submittedEvidence
        submittedEvidenceError
        evidenceProjectionError
        review {
          state
          detail
          actor
        }
      }
    }
  }
`

type RelayVerificationReview =
  GoalsTabReadsVerificationRequestsQuery['response']['verificationRequests']['requests'][number]['review']

function mapVerificationReview(review: RelayVerificationReview | null | undefined): ReviewObservation {
  if (!review) return { kind: 'absent' }
  const detail = asNonEmptyString(review.detail)
  switch (review.state) {
    case 'UNOBSERVED':
      return { kind: 'unobserved', detail }
    case 'RUNNING':
      return { kind: 'running', detail }
    case 'EXECUTION_PENDING':
      return { kind: 'execution_pending', detail }
    case 'APPROVED':
      return { kind: 'approved', detail }
    case 'REJECTED':
      return { kind: 'rejected', detail }
    case 'SUPERSEDED':
      return { kind: 'superseded', detail }
    case 'UNAVAILABLE':
      return { kind: 'stopped', cause: 'unavailable', detail }
    case 'NOT_REVIEWED':
      return { kind: 'stopped', cause: 'not_reviewed', detail }
    case 'COMMIT_FAILED':
      return { kind: 'stopped', cause: 'commit_failed', detail }
    case 'EXECUTION_REPAIR_REQUIRED':
      return { kind: 'stopped', cause: 'execution_repair_required', detail }
    case 'FAILED':
      return { kind: 'stopped', cause: 'failed', detail }
    case 'CANCELLED':
      return { kind: 'stopped', cause: 'cancelled', detail }
    default: {
      const unnamed: '%future added value' = review.state
      return { kind: 'unrecognized', state: String(unnamed), detail }
    }
  }
}

function mapVerificationListResponse(
  data: GoalsTabReadsVerificationRequestsQuery['response'],
): Result<VerificationListRead, ApiError> {
  const vr = data?.verificationRequests
  if (!vr) {
    return err(decodeFailed('검증 목록 응답 형식이 잘못되었습니다.'))
  }
  if (vr.backlogError !== undefined && vr.backlogError !== null) {
    return err(decodeFailed(asNonEmptyString(vr.backlogError) ?? 'Task 대기열을 읽지 못했습니다.', 'verification_backlog_error'))
  }
  if (!Array.isArray(vr.requests as unknown)) {
    return err(decodeFailed('응답에서 검증 목록을 확인할 수 없습니다.'))
  }
  const items: VerificationRequestItem[] = []
  for (const row of vr.requests) {
    const requestId = asNonEmptyString(row.requestId)
    const taskId = asNonEmptyString(row.taskId)
    if (!requestId || !taskId) continue
    const aggregateError = asNonEmptyString(row.evidenceProjectionError)
    const submittedError = asNonEmptyString(row.submittedEvidenceError)
    const requiredArtifactsFailed =
      row.requiredArtifacts.length === 0
      && aggregateError !== null
      && aggregateError !== submittedError
    const requiredArtifacts: VerificationLines = requiredArtifactsFailed
      ? { kind: 'unavailable', reason: null }
      : { kind: 'reported', lines: row.requiredArtifacts }
    const submittedEvidence: VerificationLines = submittedError !== null
      ? { kind: 'unavailable', reason: submittedError }
      : { kind: 'reported', lines: row.submittedEvidence }
    items.push({
      requestId,
      taskId,
      taskTitle: asString(row.taskTitle, taskId),
      submittedBy: asString(row.submittedBy, 'unknown'),
      createdAt: typeof row.createdAt === 'string' ? row.createdAt : null,
      completionContract: { kind: 'reported', lines: row.completionContract },
      requiredArtifacts,
      submittedEvidence,
      evidenceProjectionError: aggregateError !== null && aggregateError !== submittedError ? aggregateError : null,
      review: mapVerificationReview(row.review),
    })
  }
  return ok({
    rows: items,
    incomplete: vr.truncated === true
      || (asSafeInt(vr.awaitingUnresolvedTotal) ?? 0) > 0
      || (asSafeInt(vr.unreadableTotal) ?? 0) > 0
      || items.length < vr.requests.length,
    recovery: asNonEmptyString(vr.backlogRecovery),
  })
}

export function refreshVerificationList(reason: FetchReason): Promise<unknown> {
  if (isSharedWorkspaceReadOnly(authSession.peek())) return Promise.resolve()
  return resourceCache.fetch<VerificationListRead>(
    verificationListKey,
    async (signal) => {
      const res = await fetchRelayQuery<GoalsTabReadsVerificationRequestsQuery>(
        goalsTabReadsVerificationRequestsQuery,
        {},
        { signal },
      )
      return res.ok ? mapVerificationListResponse(res.value) : res
    },
    { ttlMs: READ_TTL_MS, topics: verificationTopics, reason },
  )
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
  preloadWorkspaceMaterials()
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
        // burst asks for one read, not one per change.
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
 * Calls `reread` when the waiting Goals are answered as they were before a change. The Shell and the Inbox read them
 * into this store too, so that answer sets a Goal back to waiting here, and no later answer of theirs names a Goal
 * that waits no more. This tab's list has every Goal and puts it right.
 */
function followOvertakenWaitingGoals(reread: () => void): () => void {
  const waiting = resourceCache.observe<StoreReadReceipt>(inboxGoalsRead.key)
  const known = waiting.peek()
  let last = known.kind === 'value' ? known.data : null
  return waiting.subscribe((recorded) => {
    if (recorded.kind !== 'value' || recorded.data === last) return
    last = recorded.data
    // Stale on arrival: a change came while it was out. An answer that turns stale later is not a new one.
    if (recorded.stale) reread()
  })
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
    const rereadGoals = () => {
      resourceCache.invalidateKey(goalListKey)
      goalUpdates.schedule()
    }
    const stopFollowing = followReads([...GOAL_READS, ...VERIFICATION_READS], (due, cause) => {
      // The handshake of a stream that may be behind has marked every cached answer stale.
      if (cause === 'maybe_behind') {
        refreshBoth()
        return
      }
      if (!isEpochCurrent(epoch)) return
      // A name this build does not know marks no cached answer, so each due list is marked here.
      if (due.some((read) => GOAL_READS.includes(read))) rereadGoals()
      if (due.some((read) => VERIFICATION_READS.includes(read))) {
        resourceCache.invalidateKey(verificationListKey)
        verificationUpdates.schedule()
      }
    })
    const stopFollowingWaitingGoals = followOvertakenWaitingGoals(rereadGoals)
    // Observe changes before starting the reads they can invalidate. A read
    // the opening event already started is joined or, within its TTL, kept.
    if (isEpochCurrent(epoch)) void startGoalsTabReads('mount')
    return () => {
      openGoalsTabs -= 1
      stopFollowing()
      stopFollowingWaitingGoals()
      goalUpdates.cancel()
      verificationUpdates.cancel()
    }
  }, [epoch, canReadMember])

  return goalsTabOpening(session, getRelayEnvironment(), preparation, recorded)
}
