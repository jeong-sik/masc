import { useEffect, useRef, useState } from 'react'
import { graphql } from 'relay-runtime'
import type { TaskPlanSectionQuery } from '../../__generated__/TaskPlanSectionQuery.graphql'
import { isEpochCurrent, sessionEpoch } from '../../core/auth'
import { fetchRelaySnapshot } from '../../core/relay-environment'
import { formatDateTimeKo } from '../../lib/format-time'
import { html } from '../../lib/html'
import { isRecord } from '../../lib/type-guards'

const planQuery = graphql`
  query TaskPlanSectionQuery($taskId: String!, $revision: String) {
    taskInspection(taskId: $taskId) {
      __typename
      ... on TaskInspectionBacklog {
        taskId
        runPlan(revision: $revision) {
          __typename
          ... on TaskPlanRevision { taskId revision previousRevision updatedAt plan }
          ... on TaskPlanNotStarted { taskId }
          ... on TaskPlanUnavailable { taskId reason }
        }
      }
      ... on TaskInspectionArchive {
        taskId
        runPlan(revision: $revision) {
          __typename
          ... on TaskPlanRevision { taskId revision previousRevision updatedAt plan }
          ... on TaskPlanNotStarted { taskId }
          ... on TaskPlanUnavailable { taskId reason }
        }
      }
      ... on TaskInspectionDeletionRecorded { __typename }
      ... on TaskInspectionInvalidRequest { __typename }
      ... on TaskInspectionNotObserved { __typename }
      ... on TaskInspectionUnavailable { __typename }
    }
  }
`

type Inspection = TaskPlanSectionQuery['response']['taskInspection']
type Plan = Extract<Inspection, { readonly __typename: 'TaskInspectionBacklog' }>['runPlan']
type Revision = Extract<Plan, { readonly __typename: 'TaskPlanRevision' }>
type Requested = string | null // null asks the server for the latest committed revision.
type Answer =
  | { kind: 'absent' }
  | { kind: 'found'; row: Revision }
  | { kind: 'failed'; message: string; requested: Requested }

function failure(requested: Requested, message: string): Answer {
  return { kind: 'failed', requested, message }
}

function hasExactNumbers(row: Revision): boolean {
  // Revisions are decimal strings. Number loses precision before the server runs out of ids.
  if (typeof row.revision !== 'string' || !/^(0|[1-9][0-9]*)$/.test(row.revision)) return false
  if (row.revision === '0') return row.previousRevision === null
  return row.previousRevision === String(BigInt(row.revision) - 1n)
}

function answerFor(taskId: string, requested: Requested, inspection: Inspection): Answer {
  const invalid = failure(requested, '요청한 작업과 판에 맞는 응답을 받지 못했습니다.')
  const envelope: unknown = inspection
  if (!isRecord(envelope)) return invalid
  switch (inspection.__typename) {
    case 'TaskInspectionDeletionRecorded':
    case 'TaskInspectionNotObserved':
      return failure(requested, '작업을 목록이나 보관함에서 찾을 수 없습니다.')
    case 'TaskInspectionUnavailable':
      return failure(requested, '작업을 조회할 수 없습니다.')
    case 'TaskInspectionInvalidRequest':
      return failure(requested, '작업 ID를 확인하세요.')
    case 'TaskInspectionArchive':
    case 'TaskInspectionBacklog':
      break
    default:
      return invalid
  }
  const row = inspection.runPlan
  const received: unknown = row
  if (inspection.taskId !== taskId || !isRecord(received) || received.taskId !== taskId) return invalid
  switch (row.__typename) {
    case 'TaskPlanNotStarted':
      return requested === null ? { kind: 'absent' } : invalid
    case 'TaskPlanRevision':
      if (!hasExactNumbers(row) || (requested !== null && row.revision !== requested)
        || typeof row.plan !== 'string' || typeof row.updatedAt !== 'string') return invalid
      return { kind: 'found', row }
    case 'TaskPlanUnavailable':
      switch (row.reason) {
        case 'INVALID_REVISION': return failure(requested, '판 번호가 올바르지 않습니다.')
        case 'REVISION_NOT_FOUND': return failure(requested, '요청한 판이 없습니다.')
        case 'UNREADABLE': return failure(requested, '저장된 계획을 읽을 수 없습니다.')
        default: return invalid
      }
    default:
      return invalid
  }
}

/** Keyed by session and Task. Closing drops the body and reopening asks for the latest plan. */
export function TaskPlanSection({ taskId }: { readonly taskId: string }) {
  const [read, setRead] = useState<Answer | { kind: 'closed' | 'reading' }>({ kind: 'closed' })
  const pending = useRef<AbortController | null>(null)
  const epoch = sessionEpoch.value

  useEffect(() => () => { pending.current?.abort() }, [])

  function load(requested: Requested) {
    if (pending.current || !isEpochCurrent(epoch)) return
    const controller = new AbortController()
    pending.current = controller
    setRead({ kind: 'reading' })
    void fetchRelaySnapshot<TaskPlanSectionQuery>(
      planQuery, { taskId, revision: requested }, { signal: controller.signal, noStore: true },
    ).then(result => {
      if (controller.signal.aborted || !isEpochCurrent(epoch)) return
      pending.current = null
      if (!result.ok) {
        setRead(failure(requested, result.error.kind === 'forbidden'
          ? '작업 계획을 읽을 권한이 없습니다.' : '작업 계획을 불러오지 못했습니다.'))
        return
      }
      setRead(answerFor(taskId, requested, result.value.taskInspection))
    })
  }

  function toggle(event: { readonly currentTarget: HTMLDetailsElement }) {
    if (event.currentTarget.open) {
      load(null)
    } else {
      pending.current?.abort()
      pending.current = null
      setRead({ kind: 'closed' })
    }
  }

  const previous = read.kind === 'found' ? read.row.previousRevision : null
  return html`
    <details className="ap-disclosure" aria-label="작업 계획" onToggle=${toggle}>
      <summary className="ap-disclosure-trigger">작업 계획</summary>
      <div className="ap-disclosure-body wk-stack-2">
        ${read.kind === 'reading' && html`<span role="status">계획을 읽고 있습니다.</span>`}
        ${read.kind === 'absent' && html`<span role="status">아직 저장한 계획이 없습니다.</span>`}
        ${read.kind === 'failed' && html`<div className="wk-notice wk-notice--err" role="alert">${read.message}</div>`}
        ${read.kind === 'found' && html`
          <div className="wk-muted-sm">${read.row.revision}판 · ${formatDateTimeKo(read.row.updatedAt)}</div>
          ${read.row.plan === ''
            ? html`<span role="status">이 판의 본문은 비어 있습니다.</span>`
            : html`<pre className="wk-body-pre wk-task-plan">${read.row.plan}</pre>`}
        `}
        <div className="wk-row-wrap">
          ${typeof previous === 'string' && html`
            <button className="btn-ghost" type="button" onClick=${() => load(previous)}>이전 판</button>
          `}
          ${read.kind === 'failed' && html`
            <button className="btn-ghost" type="button" onClick=${() => load(read.requested)}>다시 시도</button>
          `}
          ${(read.kind === 'found' || read.kind === 'absent' || (read.kind === 'failed' && read.requested !== null)) && html`
            <button className="btn-ghost" type="button" onClick=${() => load(null)}>최신 판 읽기</button>
          `}
        </div>
      </div>
    </details>
  `
}
