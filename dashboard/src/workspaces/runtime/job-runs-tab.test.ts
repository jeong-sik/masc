// @vitest-environment happy-dom
import { act, cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { ExactLaneRunSummary, LaneRunRecord, LaneRunSummary, LaneRunsResponse } from '../../api/dashboard-exact-lane-runs'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { html } from '../../lib/html'
import { err, ok } from '../../lib/result'
import { jobRunsPath, modelJobPath, ROUTE } from '../../routes/paths'
import { resolveRoute } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { JobRunsTab } from './job-runs-tab'
import type { WorkspaceInspectPayload } from './types'

const reads = vi.hoisted(() => ({ page: vi.fn(), run: vi.fn() }))
vi.mock('../../api/dashboard-exact-lane-runs', async () => ({
  ...await vi.importActual<typeof import('../../api/dashboard-exact-lane-runs')>('../../api/dashboard-exact-lane-runs'),
  fetchLaneRunsPageGql: reads.page,
  fetchLaneRunDetailGql: reads.run,
}))

const NOTES: ExactLaneRunSummary = {
  runId: 'run-notes', runKind: 'exact_output', lane: 'librarian_exact', subjectId: null, actor: 'alpha',
  startedAt: 1_790_000_000, status: 'failed', elapsedSeconds: 12, code: 'provider_error', detail: 'HTTP 500',
}
const UNSAVED: ExactLaneRunSummary = {
  runId: 'run-unsaved', runKind: 'exact_output', lane: 'candle_appraiser', subjectId: 'task-7', actor: '/srv/masc',
  startedAt: 1_789_999_990, status: 'completion_persistence_failed', elapsedSeconds: 3,
  intendedStatus: 'succeeded', persistenceState: 'not_persisted', persistenceError: 'disk full',
}
const CHECK: LaneRunSummary = {
  runId: 'run-check', runKind: 'task_verification', lane: 'verifier_exact', subjectId: 'task-1', actor: 'verifier',
  startedAt: 1_789_999_980, status: 'rejected',
}

const page = (runs: LaneRunSummary[], hasMore = false): LaneRunsResponse =>
  ({ runs, count: runs.length, total: runs.length, hasMore, generatedAt: '2026-12-10T00:00:00Z' })

async function settle(): Promise<void> {
  await act(async () => { await Promise.resolve() })
}

/** Renders the tab at an address, and what a row opens in the drawer beside it. */
async function openTab(address: string = ROUTE.jobRuns) {
  const opened: WorkspaceInspectPayload[] = []
  const tab = (at: string) => html`<${JobRunsTab} route=${resolveRoute(at)} subroute="job-runs" onInspect=${(payload: WorkspaceInspectPayload) => { opened.push(payload) }} />`
  const view = render(tab(address))
  await settle()
  const moveTo = async (at: string) => {
    view.rerender(tab(at))
    await settle()
  }
  const inspect = async (name: string) => {
    fireEvent.click(screen.getByText(name))
    const drawer = render(html`${opened.at(-1)!.render!()}`)
    await settle()
    return drawer.container
  }
  return { ...view, inspect, moveTo }
}

describe('the record of internal jobs', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resourceCache.clearAll()
    reads.page.mockReset().mockResolvedValue(ok(page([NOTES, UNSAVED, CHECK])))
    reads.run.mockReset()
    authSession.value = makeSignedInSession({ role: 'admin' })
  })
  afterEach(() => {
    cleanup()
    resourceCache.clearAll()
    resetAuthStateForTests()
  })

  it('says what each run was, how it went, why it failed and who it was for', async () => {
    await openTab()
    const table = within(screen.getByRole('table'))
    const row = (name: string) => within(table.getByText(name).closest('tr')!)
    expect(row('작업 요약 기록').getByText('실패')).toBeTruthy()
    expect(row('작업 요약 기록').getByText('provider_error · HTTP 500')).toBeTruthy()
    expect(row('작업 요약 기록').getByText('alpha')).toBeTruthy()
    // An appraiser's actor is a path and a review's is the verifier: neither is a Keeper.
    expect(screen.queryByText('/srv/masc')).toBeNull()
    expect(row('작업 검증').getByText('반려')).toBeTruthy()
    expect(row('작업 검증').queryByText('verifier')).toBeNull()
  })

  it('shows a job it has no words for by its id, and calls nobody its Keeper', async () => {
    reads.page.mockResolvedValue(ok(page([{ ...NOTES, lane: 'job_of_a_newer_server', actor: 'someone' }])))
    await openTab()
    const row = within(screen.getByText('job_of_a_newer_server').closest('tr')!)
    expect(row.getByText('실패')).toBeTruthy()
    expect(row.queryByText('someone')).toBeNull()
    expect(row.queryAllByRole('cell').map((cell) => cell.textContent)[3]).toBe('')
  })

  it('opens a run on what the list knew, then the answer, and keeps the first when the rest cannot be read', async () => {
    const { inspect } = await openTab()
    const record: LaneRunRecord = {
      ...NOTES, input: { kind: 'exact', payload: null }, output: { note: 'half done' },
      payloadAvailability: {
        input: { state: 'unavailable', error: { code: 'missing_registration', message: 'no registration row' } },
        output: { state: 'available' },
      },
      skillEvidence: { state: 'no_keeper_skills' },
    }
    reads.run.mockResolvedValueOnce(ok(record))
    const read = await inspect('작업 요약 기록')
    expect(reads.run.mock.calls[0]?.[0]).toBe('run-notes')
    expect(read.textContent).toContain('half done')
    expect(read.textContent).toContain('보낸 내용을 읽지 못했습니다. no registration row')

    reads.run.mockResolvedValueOnce(err({ kind: 'network', status: null, code: 'offline', message: 'server away', retryable: true }))
    const unread = await inspect('Candle 보상')
    expect(unread.textContent).toContain('완료 기록을 저장하지 못함')
    expect(unread.textContent).toContain('실제 결과: 끝남')
    expect(unread.textContent).toContain('자세한 기록을 읽지 못했습니다. server away')
  })

  it('asks for the runs before the last one shown, and starts from the latest when the kind changes', async () => {
    reads.page.mockResolvedValue(ok(page([NOTES, CHECK], true)))
    await openTab()
    fireEvent.click(screen.getByRole('button', { name: '더 이전' }))
    await settle()
    expect(reads.page.mock.lastCall?.[0]).toMatchObject({ before: { startedAt: CHECK.startedAt, runId: 'run-check' } })

    fireEvent.click(screen.getByRole('radio', { name: '목표 검증' }))
    await settle()
    expect(reads.page.mock.lastCall?.[0]).toMatchObject({ runKind: 'goal_verification', before: undefined })
  })

  it('shows the runs of the job its address names, from the latest, and leads from a run to that job', async () => {
    reads.page.mockResolvedValue(ok(page([NOTES], true)))
    const { inspect, moveTo } = await openTab(jobRunsPath('librarian_exact'))
    const asked = () => reads.page.mock.lastCall?.[0]
    expect(asked()).toMatchObject({ lane: 'librarian_exact', before: undefined })
    expect(asked()).not.toHaveProperty('runKind')
    expect(screen.queryByRole('radio')).toBeNull()

    fireEvent.click(screen.getByRole('button', { name: '더 이전' }))
    await settle()
    expect(asked()).toMatchObject({ lane: 'librarian_exact', before: { runId: 'run-notes' } })
    await moveTo(jobRunsPath('verifier_exact'))
    expect(asked()).toMatchObject({ lane: 'verifier_exact', before: undefined })
    await moveTo(ROUTE.jobRuns)
    expect(asked()).not.toHaveProperty('lane')
    expect(screen.getAllByRole('radio').length).toBeGreaterThan(0)

    reads.run.mockResolvedValue(err({ kind: 'network', status: null, code: 'offline', message: 'server away', retryable: true }))
    const run = await inspect('작업 요약 기록')
    expect([...run.querySelectorAll('a')].map((link) => link.getAttribute('href')))
      .toEqual([`#${modelJobPath('librarian_exact')}`, `#${jobRunsPath('librarian_exact')}`])
  })

  it('asks the server for nothing when the person is not an admin', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    await openTab()
    expect(screen.getByText('관리자만 볼 수 있습니다.')).toBeTruthy()
    expect(reads.page).not.toHaveBeenCalled()
  })
})
