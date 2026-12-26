/**
 * A Task's verifier runs, read when a person asks for them.
 *
 * The Tasks list does not ask for the runs. The button reads the first page
 * (`TaskVerificationRunsQuery`), and further pages come from the server, one
 * Task at a time (`TaskVerificationRunsListPaginationQuery`).
 *
 * The server keeps the latest finished runs across every Task, so a Task that
 * was verified long ago can have none left.
 */

import { useState } from 'react'
import { useFragment, usePaginationFragment, usePreloadedQuery, type PreloadedQuery } from 'react-relay'
import { graphql } from 'relay-runtime'
import { html } from '../../lib/html'
import type { TaskVerificationRunsList_task$key } from '../../__generated__/TaskVerificationRunsList_task.graphql'
import type { TaskVerificationRunsListPaginationQuery } from '../../__generated__/TaskVerificationRunsListPaginationQuery.graphql'
import type { TaskVerificationRunsQuery } from '../../__generated__/TaskVerificationRunsQuery.graphql'
import type {
  TaskVerificationRunsRow_run$data,
  TaskVerificationRunsRow_run$key,
} from '../../__generated__/TaskVerificationRunsRow_run.graphql'
import { useAskedQuery } from './asked-query'
import { askedTask, unreadTask } from './asked-task'

/** Runs asked for per "더 보기". The first page size is the `count` default below. */
const NEXT_PAGE_SIZE = 5

const taskVerificationRunsRowFragment = graphql`
  fragment TaskVerificationRunsRow_run on VerificationRun {
    verificationId
    authorityActor
    state {
      __typename
      ... on VerificationRunRunning {
        running
      }
      ... on VerificationRunCompleted {
        evaluatorRuntime
        outcome {
          __typename
          ... on VerificationOutcomeApproved {
            reason
          }
          ... on VerificationOutcomeRejected {
            reason
          }
          ... on VerificationOutcomeInfrastructureUnavailable {
            detail
          }
          ... on VerificationOutcomeNotReviewed {
            gate
            detail
          }
          ... on VerificationOutcomeCommitFailed {
            detail
          }
          ... on VerificationOutcomeExecutionPending {
            detail
          }
          ... on VerificationOutcomeExecutionRepairRequired {
            detail
          }
          ... on VerificationOutcomeRaised {
            detail
          }
          ... on VerificationOutcomeReviewCancelled {
            detail
          }
          ... on VerificationOutcomeSuperseded {
            authority
          }
        }
      }
    }
  }
`

const taskVerificationRunsListFragment = graphql`
  fragment TaskVerificationRunsList_task on Task
  @argumentDefinitions(count: { type: "Int", defaultValue: 5 }, cursor: { type: "String" })
  @refetchable(queryName: "TaskVerificationRunsListPaginationQuery") {
    verificationRuns(first: $count, after: $cursor)
    @connection(key: "TaskVerificationRunsList_verificationRuns") {
      totalCount
      edges {
        node {
          id
          ...TaskVerificationRunsRow_run
        }
      }
    }
  }
`

const taskVerificationRunsQuery = graphql`
  query TaskVerificationRunsQuery($taskId: String!) {
    taskInspection(taskId: $taskId) {
      __typename
      ... on TaskInspectionBacklog {
        task {
          ...TaskVerificationRunsList_task
        }
      }
      ... on TaskInspectionArchive {
        task {
          ...TaskVerificationRunsList_task
        }
      }
      ... on TaskInspectionDeletionRecorded {
        __typename
      }
      ... on TaskInspectionInvalidRequest {
        detail
      }
      ... on TaskInspectionNotObserved {
        __typename
      }
      ... on TaskInspectionUnavailable {
        __typename
      }
    }
  }
`

type RunOutcome = Extract<
  TaskVerificationRunsRow_run$data['state'],
  { readonly __typename: 'VerificationRunCompleted' }
>['outcome']

const RELOAD_HINT = '페이지를 새로고침하세요.'

/** The outcome's own word, and why the run ended so. */
function outcomeView(outcome: RunOutcome): { readonly status: string; readonly cause: string | null } {
  switch (outcome.__typename) {
    case 'VerificationOutcomeApproved':
      return { status: 'approved', cause: outcome.reason }
    case 'VerificationOutcomeRejected':
      return { status: 'rejected', cause: outcome.reason }
    case 'VerificationOutcomeInfrastructureUnavailable':
      return { status: 'infrastructure_unavailable', cause: outcome.detail }
    case 'VerificationOutcomeNotReviewed':
      return { status: 'not_reviewed', cause: outcome.detail }
    case 'VerificationOutcomeCommitFailed':
      return { status: 'commit_failed', cause: outcome.detail }
    case 'VerificationOutcomeExecutionPending':
      return { status: 'execution_pending', cause: outcome.detail }
    case 'VerificationOutcomeExecutionRepairRequired':
      return { status: 'execution_repair_required', cause: outcome.detail }
    case 'VerificationOutcomeRaised':
      return { status: 'raised', cause: outcome.detail }
    case 'VerificationOutcomeReviewCancelled':
      return { status: 'review_cancelled', cause: outcome.detail }
    case 'VerificationOutcomeSuperseded':
      return { status: 'superseded_by', cause: outcome.authority }
    default: {
      // A member this build does not know arrives under its own name.
      const unnamed: '%other' = outcome.__typename
      return { status: `알 수 없는 결과 (${unnamed})`, cause: RELOAD_HINT }
    }
  }
}

function TaskVerificationRunRow(props: { readonly run: TaskVerificationRunsRow_run$key }) {
  const run = useFragment(taskVerificationRunsRowFragment, props.run)
  const row = (status: string, line: string, cause: string | null) => html`
    <div className="wk-kv" data-testid="task-verification-run">
      <div className="wk-row-top">
        <span className="mono wk-sub-id">${run.verificationId}</span>
        <span className="wk-badge">${status}</span>
      </div>
      <div className="wk-muted-sm">${line}</div>
      ${cause && html`<div className="wk-body-pre">${cause}</div>`}
    </div>
  `
  const state = run.state
  switch (state.__typename) {
    case 'VerificationRunRunning':
      return row('running', run.authorityActor, null)
    case 'VerificationRunCompleted': {
      const { outcome, evaluatorRuntime } = state
      const { status, cause } = outcomeView(outcome)
      // Which gate gave no verdict.
      const gate = outcome.__typename === 'VerificationOutcomeNotReviewed' ? `gate:${outcome.gate}` : null
      return row(status, [run.authorityActor, evaluatorRuntime, gate].filter(Boolean).join(' · '), cause)
    }
    default: {
      const unnamed: '%other' = state.__typename
      return row(`알 수 없는 상태 (${unnamed})`, run.authorityActor, RELOAD_HINT)
    }
  }
}

/** The Task's verifier runs the server still holds, newest first. */
function TaskVerificationRunList(props: { readonly task: TaskVerificationRunsList_task$key }) {
  const { data, loadNext, hasNext, isLoadingNext } = usePaginationFragment<
    TaskVerificationRunsListPaginationQuery,
    TaskVerificationRunsList_task$key
  >(taskVerificationRunsListFragment, props.task)
  const [pageError, setPageError] = useState<string | null>(null)
  const runs = data.verificationRuns
  // The server sends null only next to an error, and an answer with an error
  // does not reach the store.
  if (runs == null) return null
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
      <div className="wk-muted-sm">검증기 실행 기록 (${runs.totalCount})</div>
      ${runs.edges.length === 0
        ? html`<p className="wk-muted-sm wk-mt-1">서버가 보관 중인 이 Task의 검증기 실행 기록이 없습니다.</p>`
        : html`
            <div className="wk-stack-1 wk-mt-1">
              ${runs.edges.map((edge) => html`<${TaskVerificationRunRow} key=${edge.node.id} run=${edge.node} />`)}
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

function TaskVerificationRunsAnswer(props: { readonly queryRef: PreloadedQuery<TaskVerificationRunsQuery> }) {
  const { taskInspection } = usePreloadedQuery<TaskVerificationRunsQuery>(taskVerificationRunsQuery, props.queryRef)
  const asked = askedTask(taskInspection)
  switch (asked.kind) {
    case 'found':
      return html`<${TaskVerificationRunList} task=${asked.task} />`
    case 'not_found':
      return html`<div className="wk-notice wk-notice--warn wk-mt-1" role="status">${asked.reason}</div>`
  }
}

/** Takes a `key` that changes with the Task and the session, because its read belongs to both. */
export function TaskVerificationRuns(props: { readonly taskId: string }) {
  const { answer, reading, failure, ask } = useAskedQuery<TaskVerificationRunsQuery>(
    taskVerificationRunsQuery,
    { taskId: props.taskId },
    unreadTask,
  )
  return html`
    <div className="wk-mt-1" data-testid="task-verification-runs">
      <button type="button" className="btn-ghost" disabled=${reading} onClick=${ask}>
        ${reading ? '실행 기록 불러오는 중…' : (answer === null ? '검증기 실행 기록 조회' : '검증기 실행 기록 새로고침')}
      </button>
      ${failure !== null && html`<div className="wk-notice wk-notice--err wk-mt-1" role="alert">${failure}</div>`}
      ${answer !== null && html`<${TaskVerificationRunsAnswer} queryRef=${answer} />`}
    </div>
  `
}
