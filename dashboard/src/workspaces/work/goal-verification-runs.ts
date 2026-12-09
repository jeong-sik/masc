/**
 * A Goal's verifier runs and the run behind its proof verdict.
 *
 * The Goals tab's query spreads `GoalVerificationRunsSection_goal` and
 * `GoalVerificationRunsProof_goal`, so the Goal's id and its verdict's run
 * come with the Goal list. The run list does not. The Goal list is read again
 * on every goal change, and a read without a cursor puts a connection back to
 * its first page, so pages already loaded would vanish. The run list is its
 * own query (`GoalVerificationRunsQuery`), started by the button. Further
 * pages come from the server, one Goal at a time
 * (`GoalVerificationRunsListPaginationQuery`).
 *
 * The server keeps the latest finished runs across every Goal, so a verdict
 * can outlive its run. After a restart a run that was still running is
 * missing until the verifier publishes it again. In both cases the verdict's
 * `verificationRun` is the unavailable member, and this module says so
 * instead of showing a run.
 */

import { useState } from 'react'
import {
  useFragment,
  usePaginationFragment,
  usePreloadedQuery,
  useQueryLoader,
  useRelayEnvironment,
  type PreloadedQuery,
} from 'react-relay'
import { graphql } from 'relay-runtime'
import { fetchRelayQuery } from '../../core/relay-environment'
import { html } from '../../lib/html'
import type {
  GoalVerificationRunsRow_run$data,
  GoalVerificationRunsRow_run$key,
} from '../../__generated__/GoalVerificationRunsRow_run.graphql'
import type { GoalVerificationRunsList_goal$key } from '../../__generated__/GoalVerificationRunsList_goal.graphql'
import type { GoalVerificationRunsListPaginationQuery } from '../../__generated__/GoalVerificationRunsListPaginationQuery.graphql'
import type { GoalVerificationRunsQuery } from '../../__generated__/GoalVerificationRunsQuery.graphql'
import type { GoalVerificationRunsSection_goal$key } from '../../__generated__/GoalVerificationRunsSection_goal.graphql'
import type {
  GoalVerificationRunsProof_goal$data,
  GoalVerificationRunsProof_goal$key,
} from '../../__generated__/GoalVerificationRunsProof_goal.graphql'

/** Runs asked for per "더 보기". The first page size is the `count` default below. */
const NEXT_PAGE_SIZE = 5

const goalVerificationRunsRowFragment = graphql`
  fragment GoalVerificationRunsRow_run on GoalVerificationReviewRun {
    runId
    authorityActor
    state {
      __typename
      ... on GoalVerificationRunRunning {
        running
      }
      ... on GoalVerificationRunCompleted {
        evaluatorRuntime
        evaluatedVerdict {
          decision
          reason
        }
        outcome {
          __typename
          ... on GoalVerificationOutcomeReviewed {
            reviewed
          }
          ... on GoalVerificationOutcomeCommitted {
            committed
          }
          ... on GoalVerificationOutcomeDeferred {
            detail
          }
          ... on GoalVerificationOutcomeRaised {
            detail
          }
          ... on GoalVerificationOutcomeSuperseded {
            detail
          }
          ... on GoalVerificationOutcomeReviewCancelled {
            detail
          }
        }
      }
    }
  }
`

const goalVerificationRunsListFragment = graphql`
  fragment GoalVerificationRunsList_goal on Goal
  @argumentDefinitions(count: { type: "Int", defaultValue: 5 }, cursor: { type: "String" })
  @refetchable(queryName: "GoalVerificationRunsListPaginationQuery") {
    verificationRuns(first: $count, after: $cursor)
    @connection(key: "GoalVerificationRunsList_verificationRuns") {
      totalCount
      edges {
        node {
          id
          ...GoalVerificationRunsRow_run
        }
      }
    }
  }
`

const goalVerificationRunsSectionFragment = graphql`
  fragment GoalVerificationRunsSection_goal on Goal {
    id
  }
`

const goalVerificationRunsQuery = graphql`
  query GoalVerificationRunsQuery($id: ID!) {
    node(id: $id) {
      __typename
      ...GoalVerificationRunsList_goal @alias(as: "goal")
    }
  }
`

const goalVerificationRunsProofFragment = graphql`
  fragment GoalVerificationRunsProof_goal on Goal {
    verification {
      __typename
      ... on GoalVerificationRecord {
        completion {
          __typename
          ... on GoalProofProven {
            verdict {
              verificationRunId
              verificationRun {
                __typename
                ... on GoalVerificationReviewRun {
                runId
                ...GoalVerificationRunsRow_run @alias
                }
                ... on GoalVerificationReviewRunUnavailable {
                  reason
                }
              }
            }
          }
          ... on GoalProofRefuted {
            verdict {
              verificationRunId
              verificationRun {
                __typename
                ... on GoalVerificationReviewRun {
                runId
                ...GoalVerificationRunsRow_run @alias
                }
                ... on GoalVerificationReviewRunUnavailable {
                  reason
                }
              }
            }
          }
          ... on GoalHumanConfirmed {
            verdict {
              verificationRunId
              verificationRun {
                __typename
                ... on GoalVerificationReviewRun {
                runId
                ...GoalVerificationRunsRow_run @alias
                }
                ... on GoalVerificationReviewRunUnavailable {
                  reason
                }
              }
            }
          }
          ... on GoalStaleCriterion {
            historicalCompletion {
              __typename
              ... on GoalHistoricalProofProven {
                verdict {
                  verificationRunId
                  verificationRun {
                    __typename
                    ... on GoalVerificationReviewRun {
                    runId
                    ...GoalVerificationRunsRow_run @alias
                    }
                    ... on GoalVerificationReviewRunUnavailable {
                      reason
                    }
                  }
                }
              }
              ... on GoalProofRefuted {
                verdict {
                  verificationRunId
                  verificationRun {
                    __typename
                    ... on GoalVerificationReviewRun {
                    runId
                    ...GoalVerificationRunsRow_run @alias
                    }
                    ... on GoalVerificationReviewRunUnavailable {
                      reason
                    }
                  }
                }
              }
              ... on GoalHistoricalHumanConfirmed {
                verdict {
                  verificationRunId
                  verificationRun {
                    __typename
                    ... on GoalVerificationReviewRun {
                    runId
                    ...GoalVerificationRunsRow_run @alias
                    }
                    ... on GoalVerificationReviewRunUnavailable {
                      reason
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }
`

type RunState = GoalVerificationRunsRow_run$data['state']
type RunOutcome = Extract<RunState, { readonly __typename: 'GoalVerificationRunCompleted' }>['outcome']
type RunDecision = NonNullable<Extract<RunState, { readonly __typename: 'GoalVerificationRunCompleted' }>['evaluatedVerdict']>['decision']

/** The status word the run list has always shown, and the outcome's detail. */
function outcomeView(outcome: RunOutcome): { readonly status: string; readonly detail: string | null } {
  switch (outcome.__typename) {
    case 'GoalVerificationOutcomeReviewed':
      return { status: 'reviewed', detail: null }
    case 'GoalVerificationOutcomeCommitted':
      return { status: 'committed', detail: null }
    case 'GoalVerificationOutcomeDeferred':
      return { status: 'deferred', detail: outcome.detail }
    case 'GoalVerificationOutcomeRaised':
      return { status: 'raised', detail: outcome.detail }
    case 'GoalVerificationOutcomeSuperseded':
      return { status: 'superseded', detail: outcome.detail }
    case 'GoalVerificationOutcomeReviewCancelled':
      return { status: 'review_cancelled', detail: outcome.detail }
    default: {
      // A member this build does not know arrives under its own name.
      const unnamed: '%other' = outcome.__typename
      return { status: `이 화면이 모르는 결과 (${unnamed})`, detail: null }
    }
  }
}

function decisionWord(decision: RunDecision): string {
  switch (decision) {
    case 'APPROVED':
      return 'approved'
    case 'REJECTED':
      return 'rejected'
    default:
      return decision
  }
}

function GoalVerificationRunRow(props: { readonly run: GoalVerificationRunsRow_run$key }) {
  const run = useFragment(goalVerificationRunsRowFragment, props.run)
  const state = run.state
  switch (state.__typename) {
    case 'GoalVerificationRunRunning':
      return html`
        <div className="wk-kv" data-testid="goal-verification-run">
          <div className="wk-row-top">
            <span className="mono wk-sub-id">${run.runId}</span>
            <span className="wk-badge">running</span>
          </div>
          <div className="wk-muted-sm">${run.authorityActor}</div>
        </div>
      `
    case 'GoalVerificationRunCompleted': {
      const { status, detail } = outcomeView(state.outcome)
      const verdict = state.evaluatedVerdict
      const note = detail ?? verdict?.reason ?? null
      return html`
        <div className="wk-kv" data-testid="goal-verification-run">
          <div className="wk-row-top">
            <span className="mono wk-sub-id">${run.runId}</span>
            <span className="wk-badge">${status}</span>
          </div>
          <div className="wk-muted-sm">
            ${run.authorityActor}${state.evaluatorRuntime ? ` · ${state.evaluatorRuntime}` : ''}${verdict ? ` · ${decisionWord(verdict.decision)}` : ''}
          </div>
          ${note && html`<div className="wk-body-pre">${note}</div>`}
        </div>
      `
    }
    default: {
      const unnamed: '%other' = state.__typename
      return html`
        <div className="wk-kv" data-testid="goal-verification-run">
          <div className="wk-row-top">
            <span className="mono wk-sub-id">${run.runId}</span>
            <span className="wk-badge">이 화면이 모르는 상태 (${unnamed})</span>
          </div>
        </div>
      `
    }
  }
}

/** The Goal's verifier runs the server still holds, newest first. */
function GoalVerificationRunList(props: { readonly goal: GoalVerificationRunsList_goal$key }) {
  const { data, loadNext, hasNext, isLoadingNext } = usePaginationFragment<
    GoalVerificationRunsListPaginationQuery,
    GoalVerificationRunsList_goal$key
  >(goalVerificationRunsListFragment, props.goal)
  const [pageError, setPageError] = useState<string | null>(null)
  const runs = data.verificationRuns
  const loadMore = () => {
    setPageError(null)
    loadNext(NEXT_PAGE_SIZE, {
      onComplete: (error) => {
        if (error !== null) setPageError(error.message)
      },
    })
  }
  return html`
    <div className="wk-mt-1">
      <div className="wk-muted-sm">목표 검증기 실행 기록 (${runs.totalCount})</div>
      ${runs.edges.length === 0
        ? html`<p className="wk-muted-sm wk-mt-1">서버가 보관 중인 이 목표의 검증기 실행 기록이 없습니다.</p>`
        : html`
            <div className="wk-stack-1 wk-mt-1">
              ${runs.edges.map((edge) => html`<${GoalVerificationRunRow} key=${edge.node.id} run=${edge.node} />`)}
            </div>
          `}
      ${hasNext && html`
        <button type="button" className="btn-ghost wk-mt-1" disabled=${isLoadingNext} onClick=${loadMore}>
          ${isLoadingNext ? '실행 기록 불러오는 중…' : '실행 기록 더 보기'}
        </button>
      `}
      ${pageError !== null && html`<div className="wk-notice wk-notice--err wk-mt-1" role="alert">${pageError}</div>`}
    </div>
  `
}

type ProofVerdict = Extract<
  Extract<GoalVerificationRunsProof_goal$data['verification'], { readonly __typename: 'GoalVerificationRecord' }>['completion'],
  { readonly __typename: 'GoalProofProven' }
>['verdict']

/**
 * The verdict the screen shows: the current completion's, or the historical
 * one of a stale criterion. `none` when there is no verdict.
 */
function proofVerdict(goal: GoalVerificationRunsProof_goal$data): { readonly kind: 'verdict'; readonly verdict: ProofVerdict } | { readonly kind: 'none' } {
  if (goal.verification.__typename !== 'GoalVerificationRecord') return { kind: 'none' }
  const completion = goal.verification.completion
  switch (completion.__typename) {
    case 'GoalProofProven':
    case 'GoalProofRefuted':
    case 'GoalHumanConfirmed':
      return { kind: 'verdict', verdict: completion.verdict }
    case 'GoalStaleCriterion': {
      const historical = completion.historicalCompletion
      if (historical == null) return { kind: 'none' }
      switch (historical.__typename) {
        case 'GoalHistoricalProofProven':
        case 'GoalProofRefuted':
        case 'GoalHistoricalHumanConfirmed':
          return { kind: 'verdict', verdict: historical.verdict }
        default:
          return { kind: 'none' }
      }
    }
    default:
      return { kind: 'none' }
  }
}

/** The run that produced the Goal's proof verdict, or why it is not shown. */
export function GoalProofRun(props: { readonly goal: GoalVerificationRunsProof_goal$key }) {
  const goal = useFragment(goalVerificationRunsProofFragment, props.goal)
  const shown = proofVerdict(goal)
  if (shown.kind === 'none') return null
  const { verificationRunId, verificationRun: run } = shown.verdict
  // `undefined`: this field is not in the store yet, so nothing is known.
  if (run === undefined) return null
  if (run.__typename !== 'GoalVerificationReviewRun') {
    return html`
      <div className="wk-notice wk-notice--warn" role="status" data-testid="goal-proof-run-dropped">
        이 실행 기록은 지금 서버에 없습니다. 서버는 모든 목표를 통틀어 끝난 실행을 최근 것만 보관합니다.
        서버가 다시 시작한 뒤에는 검증기가 기록을 다시 올릴 때까지 비어 있을 수 있습니다.
      </div>
    `
  }
  // The verdict has no id of its own, so its record is shared with every
  // query that reads it. The Inbox reads the verdict without this link, so a
  // newer verdict can sit beside the link the Goal list wrote for the older
  // one. Until the Goal list is read again, the run is not drawn.
  if (run.runId !== verificationRunId) return null
  const rowRun = run.GoalVerificationRunsRow_run
  if (rowRun == null) return null
  return html`
    <div data-testid="goal-proof-run">
      <div className="wk-muted-sm">이 판정을 낸 실행</div>
      <${GoalVerificationRunRow} run=${rowRun} />
    </div>
  `
}

/**
 * Where the run list's read stands. The list is drawn once the store holds
 * an answer of this Goal's runs query; a reread or a failed reread keeps it.
 */
type RunsRead =
  | { readonly kind: 'not_asked' }
  | { readonly kind: 'reading'; readonly answered: boolean }
  | { readonly kind: 'answered' }
  | { readonly kind: 'failed'; readonly answered: boolean; readonly message: string }

function runsAnswered(read: RunsRead): boolean {
  switch (read.kind) {
    case 'not_asked':
      return false
    case 'answered':
      return true
    case 'reading':
    case 'failed':
      return read.answered
  }
}

function GoalVerificationRunsAnswer(props: { readonly queryRef: PreloadedQuery<GoalVerificationRunsQuery> }) {
  const node = usePreloadedQuery<GoalVerificationRunsQuery>(goalVerificationRunsQuery, props.queryRef).node
  // `undefined`: the store lost the answer, so nothing is known.
  if (node === undefined) return null
  if (node === null) return html`<p className="wk-muted-sm wk-mt-1">서버가 이 목표를 찾지 못했습니다.</p>`
  // `goal` is null when the id names something other than a Goal.
  if (node.goal == null) {
    return html`<p className="wk-muted-sm wk-mt-1">서버가 목표 대신 다른 것을 돌려주었습니다 (${node.__typename}).</p>`
  }
  return html`<${GoalVerificationRunList} goal=${node.goal} />`
}

/** The run list of one Goal, read from the server when asked. */
export function GoalVerificationRuns(props: { readonly goal: GoalVerificationRunsSection_goal$key }) {
  const goal = useFragment(goalVerificationRunsSectionFragment, props.goal)
  const environment = useRelayEnvironment()
  const [queryRef, loadRunsQuery] = useQueryLoader<GoalVerificationRunsQuery>(goalVerificationRunsQuery)
  const [read, setRead] = useState<RunsRead>({ kind: 'not_asked' })
  const answered = runsAnswered(read)
  const readRuns = () => {
    // `store-only`: the reference retains the query before the read writes
    // the store. The network read is `fetchRelayQuery`, so the list is drawn
    // only after the store holds an answer.
    if (queryRef == null) loadRunsQuery({ id: goal.id }, { fetchPolicy: 'store-only' })
    setRead({ kind: 'reading', answered })
    void fetchRelayQuery<GoalVerificationRunsQuery>(goalVerificationRunsQuery, { id: goal.id }, { environment }).then((res) => {
      setRead(res.ok ? { kind: 'answered' } : { kind: 'failed', answered, message: res.error.message })
    })
  }
  return html`
    <div className="wk-mt-1" data-testid="goal-verification-runs">
      <button type="button" className="btn-ghost" disabled=${read.kind === 'reading'} onClick=${readRuns}>
        ${read.kind === 'reading' ? '실행 기록 불러오는 중…' : (answered ? '목표 검증기 실행 기록 새로고침' : '목표 검증기 실행 기록 조회')}
      </button>
      ${read.kind === 'failed' && html`<div className="wk-notice wk-notice--err wk-mt-1" role="alert">${read.message}</div>`}
      ${answered && queryRef != null && html`<${GoalVerificationRunsAnswer} queryRef=${queryRef} />`}
    </div>
  `
}
