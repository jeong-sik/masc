/**
 * A Task's change history: the rows the activity and audit ledgers hold for it.
 *
 * The Tasks list does not ask for the history. Opening the disclosure reads
 * the first page (`TaskHistorySectionQuery`), and its button asks for each
 * further page (`TaskHistorySectionNextPageQuery`). A change to the Task does
 * not read the history again, so the pages already loaded stay.
 *
 * When the server cannot read the ledgers, the answer says so in `problem`.
 * A later page's problem joins the list that already holds the earlier
 * events, so those stay on the screen above the notice.
 */

import { useEffect, useRef, useState } from 'react'
import {
  useFragment,
  usePreloadedQuery,
  useQueryLoader,
  useRelayEnvironment,
  type PreloadedQuery,
} from 'react-relay'
import { graphql } from 'relay-runtime'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { StructuredPayloadView } from '../../components/primitives/structured-payload'
import { fetchRelayQuery } from '../../core/relay-environment'
import { html } from '../../lib/html'
import type {
  TaskHistorySectionList_task$data,
  TaskHistorySectionList_task$key,
  TaskHistorySource,
} from '../../__generated__/TaskHistorySectionList_task.graphql'
import type { TaskHistorySectionNextPageQuery } from '../../__generated__/TaskHistorySectionNextPageQuery.graphql'
import type { TaskHistorySectionQuery } from '../../__generated__/TaskHistorySectionQuery.graphql'

/** Events asked for per "더 불러오기". The first page size is the `count` default below. */
const NEXT_PAGE_SIZE = 20

const taskHistorySectionListFragment = graphql`
  fragment TaskHistorySectionList_task on Task
  @argumentDefinitions(count: { type: "Int", defaultValue: 20 }, cursor: { type: "String" }) {
    id
    history(first: $count, after: $cursor)
    @connection(key: "TaskHistorySectionList_history") {
      edges {
        node {
          source
          file
          offset
          eventJson
        }
      }
      pageInfo {
        endCursor
        hasNextPage
      }
      problem {
        __typename
        ... on TaskHistoryInvalidEvent {
          file
          offset
        }
        ... on TaskHistoryInvalidLayout {
          entry
        }
        ... on TaskHistorySourceChanged {
          __typename
        }
        ... on TaskHistoryUnavailable {
          __typename
        }
      }
    }
  }
`

const taskHistorySectionQuery = graphql`
  query TaskHistorySectionQuery($taskId: String!) {
    taskInspection(taskId: $taskId) {
      __typename
      ... on TaskInspectionBacklog {
        task {
          ...TaskHistorySectionList_task
        }
      }
      ... on TaskInspectionArchive {
        task {
          ...TaskHistorySectionList_task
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

/** The page after `cursor`. Relay's connection handler appends it to the list the first page started. */
const taskHistorySectionNextPageQuery = graphql`
  query TaskHistorySectionNextPageQuery($id: ID!, $count: Int!, $cursor: String!) {
    node(id: $id) {
      ...TaskHistorySectionList_task @arguments(count: $count, cursor: $cursor) @alias(as: "task")
    }
  }
`

/**
 * Where the section's read stands. One read is out at a time: "더 불러오기"
 * waits while a read is out, and a reread cancels the read it replaces. Two
 * reads out together would land in either order: a reread that answers last
 * drops the page that came in meanwhile, and a next page that answers after a
 * reread still puts its `problem` on the new list, even when its events do not
 * follow the list's last cursor and Relay leaves them out. `answered` says
 * that the store holds an answer to draw; a reread or a failed reread keeps it.
 */
type HistoryRead =
  | { readonly kind: 'not_asked' }
  | { readonly kind: 'reading_first'; readonly answered: boolean }
  | { readonly kind: 'first_failed'; readonly answered: boolean; readonly message: string }
  | { readonly kind: 'answered' }
  | { readonly kind: 'reading_next' }
  | { readonly kind: 'next_failed'; readonly message: string }

function historyAnswered(read: HistoryRead): boolean {
  switch (read.kind) {
    case 'not_asked':
      return false
    case 'reading_first':
    case 'first_failed':
      return read.answered
    case 'answered':
    case 'reading_next':
    case 'next_failed':
      return true
  }
}

type AskedTask =
  | { readonly kind: 'found'; readonly task: TaskHistorySectionList_task$key }
  | { readonly kind: 'not_found'; readonly reason: string }

/** The Task the server found for the id, or why there is none to read the history of. */
function useAskedTask(queryRef: PreloadedQuery<TaskHistorySectionQuery>): AskedTask {
  const { taskInspection } = usePreloadedQuery<TaskHistorySectionQuery>(taskHistorySectionQuery, queryRef)
  switch (taskInspection.__typename) {
    case 'TaskInspectionBacklog':
    case 'TaskInspectionArchive':
      return { kind: 'found', task: taskInspection.task }
    case 'TaskInspectionDeletionRecorded':
      return { kind: 'not_found', reason: '이 Task는 삭제되었습니다.' }
    case 'TaskInspectionInvalidRequest':
      return { kind: 'not_found', reason: `서버가 이 Task id를 받지 않았습니다 (${taskInspection.detail}).` }
    case 'TaskInspectionNotObserved':
      return { kind: 'not_found', reason: '이 Task는 현재 목록과 보관함 어디에도 없습니다.' }
    case 'TaskInspectionUnavailable':
      return { kind: 'not_found', reason: '이 Task가 어디에 있는지 확인하지 못했습니다.' }
    default: {
      // A member this screen does not read arrives under its own name.
      const unnamed: '%other' = taskInspection.__typename
      return { kind: 'not_found', reason: `이 화면이 모르는 답입니다 (${unnamed}).` }
    }
  }
}

/** The ledger's folder name, which the first part of `file` also is. */
function sourceWord(source: TaskHistorySource): string {
  switch (source) {
    case 'ACTIVITY':
      return 'activity-events'
    case 'AUDIT':
      return 'events'
    default:
      return source
  }
}

/**
 * Why the read stopped. The page that met the problem shows none of its
 * events, so the notice says what cannot be shown from there on.
 */
function problemText(problem: NonNullable<TaskHistorySectionList_task$data['history']['problem']>): string {
  switch (problem.__typename) {
    // A file was rewritten, or retention removed an old one, between two reads.
    case 'TaskHistorySourceChanged':
      return '읽는 사이 이력 원장이 바뀌어 이어서 읽을 수 없습니다.'
    // The reader checks every row it passes, so the row can be another Task's.
    case 'TaskHistoryInvalidEvent':
      return `이력 파일의 줄 하나를 읽을 수 없어 이력을 더 보여 줄 수 없습니다 (${problem.file}, offset ${problem.offset}).`
    case 'TaskHistoryInvalidLayout':
      return `이력 폴더에 날짜 이름이 아닌 항목이 있어 이력을 더 보여 줄 수 없습니다 (${problem.entry}).`
    case 'TaskHistoryUnavailable':
      return '이력 저장소를 읽지 못했습니다.'
    default: {
      const unnamed: '%other' = problem.__typename
      return `이 화면이 모르는 이유로 이력을 더 보여 줄 수 없습니다 (${unnamed}).`
    }
  }
}

/** Where the next page starts: the Task and the cursor after the list's last event. */
interface NextPage {
  readonly id: string
  readonly cursor: string
}

interface AnswerProps {
  readonly read: HistoryRead
  readonly busy: boolean
  readonly onReadNext: (page: NextPage) => void
  readonly onReread: () => void
}

function TaskHistoryList(props: AnswerProps & { readonly task: TaskHistorySectionList_task$key }) {
  const { read, busy, onReadNext, onReread } = props
  const task = useFragment(taskHistorySectionListFragment, props.task)
  const { edges, pageInfo, problem } = task.history
  const nextCursor = pageInfo.hasNextPage ? pageInfo.endCursor : null
  const sourceChanged = problem?.__typename === 'TaskHistorySourceChanged'
  return html`
    ${edges.length > 0 && html`
      <ol className="wk-timeline">
        ${edges.map(({ node }) => html`
          <li key=${`${node.file}:${node.offset}`} className="wk-timeline-item">
            <div className="wk-row-top">
              <span className="mono wk-sub-id" title=${`offset ${node.offset}`}>${sourceWord(node.source)}</span>
            </div>
            <${StructuredPayloadView} value=${node.eventJson} testId="task-history-payload" />
          </li>
        `)}
      </ol>
    `}
    ${edges.length === 0 && problem == null && html`<span className="dtable-absent">기록된 이력이 없습니다.</span>`}
    ${nextCursor != null && html`
      <button type="button" className="btn-ghost" disabled=${busy} onClick=${() => onReadNext({ id: task.id, cursor: nextCursor })}>
        ${read.kind === 'reading_next' ? '불러오는 중…' : '이전 이력 더 불러오기'}
      </button>
    `}
    ${read.kind === 'next_failed' && html`<div className="wk-notice wk-notice--err" role="alert">${read.message}</div>`}
    ${problem != null && html`
      <div className=${`wk-notice wk-notice--${sourceChanged ? 'warn' : 'err'}`} role="alert">
        ${problemText(problem)}
        ${sourceChanged && html`
          <button type="button" className="btn-ghost wk-btn-compact" onClick=${onReread}>처음부터 다시 읽기</button>
        `}
      </div>
    `}
  `
}

function TaskHistoryAnswer(props: AnswerProps & { readonly queryRef: PreloadedQuery<TaskHistorySectionQuery> }) {
  const { queryRef, ...answer } = props
  const asked = useAskedTask(queryRef)
  switch (asked.kind) {
    case 'found':
      return html`<${TaskHistoryList} task=${asked.task} ...${answer} />`
    case 'not_found':
      return html`<div className="wk-notice wk-notice--warn" role="status">${asked.reason}</div>`
  }
}

/** The number of loaded events. A first page that stopped on a problem counted none, so it shows no number. */
function TaskHistoryCount(props: { readonly queryRef: PreloadedQuery<TaskHistorySectionQuery> }) {
  const asked = useAskedTask(props.queryRef)
  const task = useFragment(taskHistorySectionListFragment, asked.kind === 'found' ? asked.task : null)
  if (task == null || (task.history.edges.length === 0 && task.history.problem != null)) return null
  return html`<span> (${task.history.edges.length}건)</span>`
}

/** Takes a `key` that changes with the Task and the session, because its read belongs to both. */
export function TaskHistorySection(props: { readonly taskId: string }) {
  const environment = useRelayEnvironment()
  const [queryRef, loadHistoryQuery] = useQueryLoader<TaskHistorySectionQuery>(taskHistorySectionQuery)
  const [read, setRead] = useState<HistoryRead>({ kind: 'not_asked' })
  // The request of the read in flight. Leaving the section cancels it, and a
  // Task change leaves the section through its key.
  const inFlight = useRef<AbortController | null>(null)
  useEffect(() => () => {
    inFlight.current?.abort()
    inFlight.current = null
  }, [])
  const answered = historyAnswered(read)
  const busy = read.kind === 'reading_first' || read.kind === 'reading_next'
  /** Cancels the read in flight, if any, and returns the controller of the read that replaces it. */
  const startRead = (): AbortController => {
    inFlight.current?.abort()
    const controller = new AbortController()
    inFlight.current = controller
    return controller
  }
  /** Whether the read of `controller` is still the current one. A cancelled read's answer is dropped. */
  const endRead = (controller: AbortController): boolean => {
    if (inFlight.current !== controller) return false
    inFlight.current = null
    return true
  }
  const readFirstPage = () => {
    const variables = { taskId: props.taskId }
    // `store-only`: the reference retains the query before the read writes
    // the store. The network read is `fetchRelayQuery`, so the events are
    // drawn only after the store holds an answer, and a reread keeps them.
    if (queryRef == null) loadHistoryQuery(variables, { fetchPolicy: 'store-only' })
    const controller = startRead()
    setRead({ kind: 'reading_first', answered })
    void fetchRelayQuery<TaskHistorySectionQuery>(taskHistorySectionQuery, variables, {
      environment,
      signal: controller.signal,
    }).then((res) => {
      if (!endRead(controller)) return
      setRead(res.ok ? { kind: 'answered' } : { kind: 'first_failed', answered, message: res.error.message })
    })
  }
  // Not `usePaginationFragment`: in react-relay 21.0.1 `loadNext` cannot be
  // cancelled (its Disposable is empty), and a page that answers late still
  // reaches the list read after it. `ConnectionHandler` copies the page's
  // `problem` before it checks the `after` cursor (relay-runtime
  // `ConnectionHandler.js:70`, `:84-92`); only the events are left out.
  const readNextPage = (page: NextPage) => {
    const controller = startRead()
    setRead({ kind: 'reading_next' })
    void fetchRelayQuery<TaskHistorySectionNextPageQuery>(
      taskHistorySectionNextPageQuery,
      { id: page.id, count: NEXT_PAGE_SIZE, cursor: page.cursor },
      { environment, signal: controller.signal },
    ).then((res) => {
      if (!endRead(controller)) return
      setRead(res.ok ? { kind: 'answered' } : { kind: 'next_failed', message: res.error.message })
    })
  }
  const onToggle = (event: { readonly currentTarget: HTMLDetailsElement }) => {
    if (event.currentTarget.open && !answered && !busy) readFirstPage()
  }
  return html`
    <details
      className="ap-disclosure"
      data-testid="task-history-disclosure"
      aria-label="Task 이력 타임라인"
      onToggle=${onToggle}
    >
      <summary className="ap-disclosure-trigger">
        <span>변경 이력${answered && queryRef != null && html`<${TaskHistoryCount} queryRef=${queryRef} />`}</span>
        <span aria-hidden="true">▸</span>
      </summary>
      <div className="ap-disclosure-body">
        <div className="wk-section-head">
          <button type="button" className="btn-ghost" onClick=${readFirstPage}>처음부터 다시 읽기</button>
        </div>
        ${read.kind === 'first_failed' && html`<div className="wk-notice wk-notice--err" role="alert">${read.message}</div>`}
        ${read.kind === 'reading_first' && html`
          <span className="dtable-absent" role="status"><${InlineSpinner} /> 이력 불러오는 중…</span>
        `}
        ${answered && queryRef != null && html`
          <${TaskHistoryAnswer}
            queryRef=${queryRef}
            read=${read}
            busy=${busy}
            onReadNext=${readNextPage}
            onReread=${readFirstPage}
          />
        `}
      </div>
    </details>
  `
}
