/**
 * What MASC did behind the scenes: every run of an internal job and every
 * check of a Task or a Goal, the latest first. A row opens what the models
 * were asked and what they answered. An address that names a job shows the
 * runs of that job alone.
 */

import { useEffect, useState } from 'react'
import type {
  ExactLanePayloadAvailability,
  ExactLaneRunCursor,
  LaneRunKind,
  LaneRunRecord,
  LaneRunsResponse,
  LaneRunSummary,
} from '../../api/dashboard-exact-lane-runs'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { KeeperBadge } from '../../components/keeper-badge'
import { DataTable, StructuredPayloadView, type DataTableColumn } from '../../components/primitives'
import { ReadAgain } from '../../components/common/read-state'
import { SegmentedControl } from '../../components/primitives/segmented-control'
import { authSession, canAccessAdmin, resourceCache, sessionEpoch } from '../../core'
import type { FetchReason } from '../../core/resource-cache'
import type { ApiError } from '../../core/transport'
import { NAV_L2_SEGMENT_COPY, resolveCopy, type BilingualCopy } from '../../lib/copy'
import { formatDuration } from '../../lib/format-time'
import { html } from '../../lib/html'
import type { Result } from '../../lib/result'
import { jobRunsPath, modelJobPath, ROUTE } from '../../routes/paths'
import { counted, jobWords, say } from '../models/words'
import { exactRunTokenLines } from './exact-run-usage'
import { jobOutcome, jobRunKeeper, jobRunName, jobRunNote, jobRunOutcome, RUN_KIND_WORDS, type JobRunTone } from './job-run-words'
import { laneRunCompletionGap, persistenceStateWords } from './lane-run-view'
import { formatPastClock, formatPastInstant } from './quotas-freshness'
import { loadLaneRun, loadLaneRunsPage, type WorkspaceViewProps } from './types'
import { followRunRegistry, RUN_REGISTRY_CHANGED_TOPIC } from './use-running-lane-runs'

type KindFilter = 'all' | LaneRunKind

const KIND_FILTERS: readonly { readonly value: KindFilter; readonly words: BilingualCopy }[] = [
  { value: 'all', words: { ko: '전체', en: 'All' } },
  { value: 'exact_output', words: RUN_KIND_WORDS.exact_output },
  { value: 'task_verification', words: RUN_KIND_WORDS.task_verification },
  { value: 'goal_verification', words: RUN_KIND_WORDS.goal_verification },
]

const RUNS_PER_PAGE = 50
const RUNS_TTL_MS = 15_000

const BADGE_OF_TONE: Readonly<Record<JobRunTone, string>> = {
  good: 'ap-badge ap-badge--ok',
  working: 'ap-badge',
  stopped: 'ap-badge ap-badge--muted',
  warn: 'ap-badge ap-badge--warn',
  bad: 'ap-badge ap-badge--err',
}

function Outcome({ run }: { readonly run: LaneRunSummary }) {
  const { words, tone } = jobRunOutcome(run)
  return html`<span className=${BADGE_OF_TONE[tone]}>${resolveCopy(words)}</span>`
}

function StartedAt({ at }: { readonly at: number }) {
  const now = Date.now() / 1000
  return html`<span className="tnum" title=${formatPastInstant(at, now)}>${formatPastClock(at, now)}</span>`
}

const columns = (): readonly DataTableColumn<LaneRunSummary>[] => [
  {
    id: 'job',
    header: say('작업', 'Job'),
    sortable: true,
    sortValue: (run) => resolveCopy(jobRunName(run)),
    cell: (run) => resolveCopy(jobRunName(run)),
  },
  { id: 'outcome', header: say('결과', 'Result'), cell: (run) => html`<${Outcome} run=${run} />` },
  { id: 'note', header: say('내용', 'About'), accessor: jobRunNote },
  {
    id: 'keeper',
    header: 'Keeper',
    cell: (run) => {
      const keeper = jobRunKeeper(run)
      return keeper !== null && html`<${KeeperBadge} id=${keeper} />`
    },
  },
  {
    id: 'took',
    header: say('걸린 시간', 'Took'),
    numeric: true,
    accessor: (run) => run.elapsedSeconds,
    formatValue: (seconds) => formatDuration(Number(seconds)),
  },
  {
    id: 'started',
    header: say('시작', 'Started'),
    numeric: true,
    sortable: true,
    sortValue: (run) => run.startedAt,
    cell: (run) => html`<${StartedAt} at=${run.startedAt} />`,
  },
]

/** The result was made and not kept, so the list says less than what happened. */
function UnsavedResult({ run }: { readonly run: LaneRunSummary }) {
  const gap = laneRunCompletionGap(run)
  if (gap === null) return null
  return html`
    <div className="ap-error" role="alert">
      <strong>${resolveCopy(persistenceStateWords(gap.persistenceState))}</strong>
      <p>${say('실제 결과', 'What happened')}: ${resolveCopy(jobOutcome(gap.intendedStatus).words)}${gap.intendedCode !== null && ` · ${gap.intendedCode}: ${gap.intendedDetail ?? ''}`}</p>
      <p className="mono">${gap.persistenceError}</p>
    </div>
  `
}

function Unread({ words, availability }: { readonly words: string; readonly availability: ExactLanePayloadAvailability | null }) {
  return availability?.state === 'unavailable'
    ? html`<p className="ap-muted">${words} ${availability.error.message}</p>`
    : null
}

/** One run. What the list knows is shown at once, and stays when the rest cannot be read. */
function RunDetail({ run }: { readonly run: LaneRunSummary }) {
  const [read, setRead] = useState<Result<LaneRunRecord, ApiError> | null>(null)
  useEffect(() => {
    const reading = new AbortController()
    void loadLaneRun(run.runId, reading.signal).then((answer) => {
      if (!reading.signal.aborted) setRead(answer)
    })
    return () => reading.abort()
  }, [run.runId])
  const record = read?.ok ? read.value : null
  const shown = record ?? run
  const exact = shown.runKind === 'exact_output' ? shown : null
  const note = jobRunNote(shown)
  return html`
    <div className="flex min-w-0 flex-col gap-3">
      <div className="wka-card">
        <p><${Outcome} run=${shown} /></p>
        ${note !== null && html`<p style=${{ overflowWrap: 'anywhere' }}>${note}</p>`}
        ${typeof shown.selectedSlot === 'string' && html`<p className="ap-muted">${say('답한 모델', 'Answered by')} <span className="mono">${shown.selectedSlot}</span></p>`}
        <p className="flex flex-wrap gap-3">
          <a href=${`#${modelJobPath(shown.lane)}`}>${say('이 작업의 모델 바꾸기 →', 'Change the model of this job →')}</a>
          <a href=${`#${jobRunsPath(shown.lane)}`}>${say('이 작업의 기록만 보기', 'Only the runs of this job')}</a>
        </p>
      </div>
      <${UnsavedResult} run=${shown} />
      ${read === null && html`<p role="status"><${InlineSpinner} size="xs" /> ${say('자세한 기록을 불러오는 중입니다.', 'Loading the full record.')}</p>`}
      ${read !== null && !read.ok && html`<p className="ap-error" role="alert">${say('자세한 기록을 읽지 못했습니다.', 'The full record could not be read.')} ${read.error.message}</p>`}
      ${exact && record && html`
        <section className="wka-card">
          <h4>${say('모델을 부른 기록', 'Calls to models')}</h4>
          ${exactRunTokenLines(exact.slotObservations, exact.usage, exact.selectedSlot).map((line) =>
            html`<p key=${line} className="tnum">${line}</p>`)}
          <${StructuredPayloadView} value=${exact.slotObservations ?? { state: 'unobserved' }} defaultCollapsed=${true} testId="job-run-calls" />
        </section>
      `}
      ${record && html`
        <section className="wka-card">
          <h4>${say('답 원문', 'The answer itself')}</h4>
          <${Unread} words=${say('보낸 내용을 읽지 못했습니다.', 'What was sent could not be read.')} availability=${record.payloadAvailability.input} />
          <${Unread} words=${say('답을 읽지 못했습니다.', 'The answer could not be read.')} availability=${record.payloadAvailability.output} />
          <${StructuredPayloadView} value=${record.output} defaultCollapsed=${false} emptyText=${say('없음', 'None')} testId="job-run-answer" />
        </section>
      `}
    </div>
  `
}

/** What the memory jobs did is in the memory they wrote. Nobody finds a run of them here. */
function KeptElsewhere() {
  const own = jobWords('librarian_memory').name
  const shared = jobWords('workspace_memory_curator').name
  return html`
    ${say(`「${own.ko}」가 한 일은 각 Keeper의 기억에 있습니다.`, `What “${own.en}” did is in the memory of each Keeper.`)}${' '}
    <a href=${`#${ROUTE.knowledgeMemory}`}>${say(`「${shared.ko}」가 한 일 보기 →`, `See what “${shared.en}” did →`)}</a>
  `
}

/** Another job is another list: it starts from its latest run. */
export function JobRunsTab({ route, onInspect }: WorkspaceViewProps) {
  const job = route.query.job || null
  return html`<${JobRuns} key=${job ?? ''} job=${job} onInspect=${onInspect} />`
}

function JobRuns({ job, onInspect }: Pick<WorkspaceViewProps, 'onInspect'> & {
  /** The one job to show the runs of, or `null` for every run. */
  readonly job: string | null
}) {
  const canRead = canAccessAdmin(authSession.value)
  const epoch = sessionEpoch.value
  const [kind, setKind] = useState<KindFilter>('all')
  // The last run of each page before this one.
  const [behind, setBehind] = useState<readonly ExactLaneRunCursor[]>([])
  const before = behind[behind.length - 1]
  const key = `runtime:job-runs:${job === null ? kind : `job ${job}`}:${before ? `${before.startedAt}:${before.runId}` : 'latest'}`
  const load = (reason: FetchReason) => resourceCache.fetch<LaneRunsResponse>(
    key,
    (signal) => loadLaneRunsPage({
      limit: RUNS_PER_PAGE,
      ...(job !== null ? { lane: job } : { runKind: kind === 'all' ? undefined : kind }),
      before,
    }, signal),
    { ttlMs: RUNS_TTL_MS, topics: [RUN_REGISTRY_CHANGED_TOPIC], reason, retainOnRetryableError: true },
  )
  useEffect(() => {
    if (!canRead) return undefined
    void load('mount')
    return followRunRegistry(epoch, key, () => { void load('sse') })
  }, [key, epoch, canRead])
  const read = resourceCache.observeKeepingLastValue<LaneRunsResponse>(key).value
  const page = canRead && read.kind === 'value' ? read.data : null
  const last = page?.runs[page.runs.length - 1]

  return html`
    <div className="ov" data-testid="job-runs-tab">
      <header className="ov-head">
        <div>
          <h1>${resolveCopy(NAV_L2_SEGMENT_COPY['job-runs'])}</h1>
          <p className="ov-sub">${say('MASC가 뒤에서 한 일입니다. 최근 것이 위에 있습니다.', 'What MASC did behind the scenes, the latest first.')} <${KeptElsewhere} /></p>
        </div>
        ${canRead && html`<${ReadAgain} reads=${[read]} onReread=${() => load('manual')} />`}
      </header>
      ${!canRead
        ? html`<p className="ap-muted" role="status">${say('관리자만 볼 수 있습니다.', 'Only an admin can see this.')}</p>`
        : html`
          <div className="flex flex-wrap items-center justify-between gap-2">
            ${job !== null
              ? html`
                <p className="flex flex-wrap items-center gap-3">
                  <strong>${say(`「${jobWords(job).name.ko}」 기록만`, `Only the runs of “${jobWords(job).name.en}”`)}</strong>
                  <a href=${`#${ROUTE.jobRuns}`}>${say('모든 기록 보기', 'See every run')}</a>
                </p>
              `
              : html`
                <${SegmentedControl}
                  ariaLabel=${say('작업 종류', 'Kind of job')} value=${kind}
                  options=${KIND_FILTERS.map(({ value, words }) => ({ value, label: resolveCopy(words) }))}
                  onChange=${(next: KindFilter) => {
                    setKind(next)
                    setBehind([])
                  }}
                />
              `}
            <div className="flex items-center gap-2">
              ${page && html`<span className="ap-muted tnum">${say(`모두 ${page.total}건`, counted(page.total, 'run'))}</span>`}
              <button type="button" className="btn-ghost" disabled=${behind.length === 0} onClick=${() => setBehind(behind.slice(0, -1))}>${say('더 최근', 'Newer')}</button>
              <button
                type="button" className="btn-ghost" disabled=${!page?.hasMore || !last}
                onClick=${() => { if (last) setBehind([...behind, { startedAt: last.startedAt, runId: last.runId }]) }}
              >${say('더 이전', 'Older')}</button>
            </div>
          </div>
          ${read.kind === 'loading' && html`<p role="status"><${InlineSpinner} size="xs" /> ${say('기록을 불러오는 중입니다.', 'Loading the runs.')}</p>`}
          ${read.kind === 'failed' && html`<p className="ap-error" role="alert">${say('기록을 읽지 못했습니다.', 'The runs could not be read.')} ${read.error.message}</p>`}
          ${page && read.kind === 'value' && read.refreshError && html`<p className="ap-muted" role="status">${say('새로 읽지 못해 앞서 읽은 기록입니다.', 'These were read earlier. Reading them again failed.')}</p>`}
          ${page && html`
            <${DataTable}
              data=${page.runs} columns=${columns()} getRowId=${(run: LaneRunSummary) => run.runId}
              onRowClick=${(run: LaneRunSummary) => onInspect({
                title: resolveCopy(jobRunName(run)),
                subtitle: run.runId,
                kind: 'job_run',
                data: run,
                render: () => html`<${RunDetail} key=${run.runId} run=${run} />`,
              })}
              caption=${resolveCopy(NAV_L2_SEGMENT_COPY['job-runs'])} emptyLabel=${say('아직 한 일이 없습니다.', 'Nothing has run yet.')}
            />
          `}
        `}
    </div>
  `
}
