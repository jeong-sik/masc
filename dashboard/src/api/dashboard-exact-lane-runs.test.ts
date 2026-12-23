import { afterEach, describe, expect, it, vi } from 'vitest'
import {
  encodeLaneRunCursor,
  fetchLaneRunDetailGql,
  fetchLaneRunsPageGql,
} from './dashboard-exact-lane-runs'
import { resetRelayEnvironmentForTest } from '../core/relay-environment'

afterEach(() => {
  resetRelayEnvironmentForTest()
  vi.unstubAllGlobals()
})

describe('lane run reads', () => {
  it('requests native GraphQL filtering on both the initial and cursor page', async () => {
    const requests: { url: URL; variables: Record<string, unknown> }[] = []
    vi.stubGlobal('fetch', vi.fn(async (input: string) => {
      const url = new URL(input, 'http://fixture.invalid')
      const variables = JSON.parse(url.searchParams.get('variables') ?? '{}') as Record<string, unknown>
      requests.push({ url, variables })
      const cursor = (variables.cursor as string | null | undefined) ?? undefined
      return new Response(JSON.stringify({
        data: {
          laneRunsPage: {
            generatedAt: '2026-09-08T00:00:00Z',
            count: 1,
            total: 2,
            hasMore: cursor === undefined,
            nextCursor: cursor === undefined ? encodeLaneRunCursor({ startedAt: 100, runId: 'native-b' }) : null,
            runs: [{
              runKind: 'EXACT_OUTPUT',
              runId: cursor === undefined ? 'native-b' : 'native-a',
              lane: 'librarian_exact',
              subjectId: null,
              actor: 'keeper-fixture',
              startedAt: 100,
              cursor: encodeLaneRunCursor({ startedAt: 100, runId: cursor === undefined ? 'native-b' : 'native-a' }),
              status: 'RUNNING',
              failure: null,
              elapsedSeconds: null,
              selectedSlot: null,
              completionOrigin: null,
              usage: null,
              persistenceFailure: null,
              slotObservations: null,
            }],
          },
        },
      }), { status: 200, headers: { 'Content-Type': 'application/json' } })
    }))
    const first = await fetchLaneRunsPageGql({ runKind: 'exact_output', limit: 1 })
    if (!first.ok) throw new Error(first.error.message)
    const last = first.value.runs[0]!
    const second = await fetchLaneRunsPageGql({ runKind: 'exact_output', limit: 1, before: { startedAt: last.startedAt, runId: last.runId } })
    expect(requests).toHaveLength(2)
    for (const request of requests) {
      expect(request.url.pathname).toBe('/graphql')
      expect(request.url.searchParams.get('operationName')).toBe('DashboardExactLaneRunsPageQuery')
      expect(request.variables.runKind).toBe('EXACT_OUTPUT')
      expect(request.variables.limit).toBe(1)
    }
    expect(requests[0]!.variables.cursor ?? null).toBeNull()
    expect(requests[1]!.variables.cursor).toBe(encodeLaneRunCursor({ startedAt: 100, runId: 'native-b' }))
    expect(atob(requests[1]!.variables.cursor as string)).toBe('laneRun:4059000000000000:native-b')
    expect(first.value.total).toBe(2)
    expect(second).toMatchObject({ ok: true, value: { total: 2, hasMore: false, runs: [{ runId: 'native-a' }] } })
  })

  it('lists a run of a lane this build has no words for under its id', async () => {
    const run = {
      runKind: 'EXACT_OUTPUT', runId: 'sample', lane: 'lane_of_a_newer_server', subjectId: null,
      actor: 'fixture', startedAt: 100, cursor: encodeLaneRunCursor({ startedAt: 100, runId: 'sample' }),
      status: 'RUNNING', failure: null, elapsedSeconds: null, selectedSlot: null, completionOrigin: null,
      usage: null, persistenceFailure: null, slotObservations: null,
    }
    const laneRunsPage = { generatedAt: '2026-09-08T00:00:00Z', count: 1, total: 1, hasMore: false, nextCursor: null, runs: [run] }
    vi.stubGlobal('fetch', vi.fn(async () => Response.json({ data: { laneRunsPage } })))
    expect(await fetchLaneRunsPageGql({ runKind: 'exact_output' }))
      .toMatchObject({ ok: true, value: { runs: [{ lane: 'lane_of_a_newer_server' }] } })
  })

  it.each([null, 0, 0.125])('preserves usage with costUsd=%s on both GraphQL reads', async costUsd => {
    const usage = { inputTokens: 7, outputTokens: 4, cacheCreationInputTokens: 2, cacheReadInputTokens: 1 }
    const run = {
      runKind: 'EXACT_OUTPUT', runId: 'sample', lane: 'librarian_exact', subjectId: null,
      actor: 'fixture', startedAt: 100, cursor: encodeLaneRunCursor({ startedAt: 100, runId: 'sample' }),
      status: 'SUCCEEDED', failure: null, elapsedSeconds: 1, selectedSlot: null, completionOrigin: 'PRODUCER',
      usage: { ...usage, costUsd }, persistenceFailure: null, slotObservations: null,
    }
    const generatedAt = '2026-09-08T00:00:00Z'
    const laneRunsPage = { generatedAt, count: 1, total: 1, hasMore: false, nextCursor: null, runs: [run] }
    const laneRun = {
      __typename: 'LaneRunDetailFound', generatedAt, run, skillEvidenceState: 'NO_KEEPER_SKILLS',
      inputJson: JSON.stringify({ kind: 'exact', payload: null }), outputJson: 'null',
      inputAvailability: { state: 'AVAILABLE', error: null }, outputAvailability: { state: 'AVAILABLE', error: null },
    }
    vi.stubGlobal('fetch', vi.fn(async (input: string) => {
      const operation = new URL(input, 'http://fixture.invalid').searchParams.get('operationName')
      const data = operation === 'DashboardExactLaneRunsPageQuery' ? { laneRunsPage } : { laneRun }
      return new Response(JSON.stringify({ data }), { headers: { 'Content-Type': 'application/json' } })
    }))
    const expected = costUsd === null ? usage : { ...usage, costUsd }
    const detail = await fetchLaneRunDetailGql(run.runId)
    expect.soft(detail).toMatchObject({ ok: true, value: { runKind: 'exact_output', usage: expected } })
    if (detail.ok && detail.value.runKind === 'exact_output') expect(detail.value.usage).toEqual(expected)
    expect(await fetchLaneRunsPageGql({})).toMatchObject({ ok: true, value: { runs: [{ usage: expected }] } })
  })

  it('maps GraphQL LaneRunDetailNotFound and LaneRunDetailAmbiguous honestly', async () => {
    vi.stubGlobal('fetch', vi.fn(async (input: string) => {
      const url = new URL(input, 'http://fixture.invalid')
      const vars = JSON.parse(url.searchParams.get('variables') ?? '{}') as { runId?: string }
      const laneRun = vars.runId === 'dup'
        ? { __typename: 'LaneRunDetailAmbiguous', runId: 'dup', reason: 'matches multiple registries' }
        : { __typename: 'LaneRunDetailNotFound', runId: vars.runId ?? 'missing' }
      return new Response(JSON.stringify({ data: { laneRun } }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      })
    }))
    const missing = await fetchLaneRunDetailGql('missing')
    expect(missing.ok).toBe(false)
    if (!missing.ok) {
      expect(missing.error.kind).toBe('not_found')
      expect(missing.error.status).toBe(404)
    }
    const ambiguous = await fetchLaneRunDetailGql('dup')
    expect(ambiguous.ok).toBe(false)
    if (!ambiguous.ok) {
      expect(ambiguous.error.kind).toBe('conflict_cas')
      expect(ambiguous.error.status).toBe(409)
      expect(ambiguous.error.message).toBe('matches multiple registries')
    }
  })

  const succeeded = {
    runKind: 'EXACT_OUTPUT', runId: 'run', lane: 'board_attention_exact', subjectId: null, actor: 'fixture', startedAt: 100,
    cursor: encodeLaneRunCursor({ startedAt: 100, runId: 'run' }), status: 'SUCCEEDED', failure: null, elapsedSeconds: 1,
    selectedSlot: null as string | null, completionOrigin: 'PRODUCER', usage: null, persistenceFailure: null as unknown, slotObservations: null,
  }
  const reviewed = {
    ...succeeded, runKind: 'TASK_VERIFICATION', lane: 'verifier_exact', subjectId: 'task-1', status: 'REJECTED', completionOrigin: null,
  }
  const serve = (data: Record<string, unknown>) =>
    vi.stubGlobal('fetch', vi.fn(async () => Response.json({ data })))
  const open = (run: object, output: unknown, input: unknown = { kind: 'exact', payload: null }) => {
    serve({ laneRun: {
      __typename: 'LaneRunDetailFound', generatedAt: '2026-09-08T00:00:00Z', run, skillEvidenceState: 'NO_KEEPER_SKILLS',
      inputJson: JSON.stringify(input), outputJson: JSON.stringify(output),
      inputAvailability: { state: 'AVAILABLE', error: null }, outputAvailability: { state: 'AVAILABLE', error: null },
    } })
    return fetchLaneRunDetailGql('run')
  }
  const page = (...runs: readonly object[]) => {
    serve({ laneRunsPage: {
      generatedAt: '2026-09-08T00:00:00Z', count: runs.length, total: runs.length, hasMore: false, nextCursor: null, runs,
    } })
    return fetchLaneRunsPageGql({})
  }
  const judged = (source: object, slotId: string) => ({
    verdict: { decision: 'relevant', rationale: 'the Board post needs attention' }, slot_id: slotId, source, judged_at: 42,
  })
  const vendor = judged({
    kind: 'vendor_system_one', endpoint: 'https://judge.invalid/v1', model: 'judge-latest', request_body_sha256: 'a'.repeat(64),
  }, 'judge-latest')

  it.each([
    ['SUCCEEDED', null],
    ['COMPLETION_PERSISTENCE_FAILED', 'NOT_PERSISTED'],
    ['COMPLETION_DURABILITY_UNKNOWN', 'DURABILITY_UNKNOWN'],
  ])('names the vendor that answered a Board run (%s)', async (status, state) => {
    const persistenceFailure = state === null ? null
      : { state, intendedStatus: 'SUCCEEDED', intendedFailure: null, error: 'the append did not settle' }
    expect(await open({ ...succeeded, status, persistenceFailure }, vendor)).toMatchObject({
      ok: true, value: {
        selectedSlot: null, answerSource: { kind: 'vendor_system_one', model: 'judge-latest', endpoint: 'https://judge.invalid/v1' },
      },
    })
  })

  it('names the slot that answered a Board run, and refuses an answer from another slot', async () => {
    const answer = judged({ kind: 'cli_lane_slot' }, 'first.slot')
    expect(await open({ ...succeeded, selectedSlot: 'first.slot' }, answer)).toMatchObject({
      ok: true, value: { answerSource: { kind: 'cli_lane_slot', slotId: 'first.slot' } },
    })
    expect(await open({ ...succeeded, selectedSlot: 'second.slot' }, answer)).toMatchObject({
      ok: false, error: { kind: 'decode', message: expect.stringContaining('slot_id must match selected_slot') },
    })
  })

  it('refuses an input of a kind it does not know', async () => {
    expect(await open({ ...succeeded, lane: 'librarian_exact' }, null, { kind: 'research', payload: null }))
      .toMatchObject({ ok: false, error: { kind: 'decode', message: expect.stringContaining('unknown value "research"') } })
  })

  it('reads Task and Goal reviews on one page, each with its own statuses', async () => {
    const goal = { ...reviewed, runId: 'goal', runKind: 'GOAL_VERIFICATION', subjectId: 'goal-1', status: 'COMMITTED' }
    expect(await page(succeeded, reviewed, goal)).toMatchObject({ ok: true, value: { runs: [
      { runKind: 'exact_output' }, { runKind: 'task_verification', status: 'rejected' }, { runKind: 'goal_verification', status: 'committed' },
    ] } })
    for (const run of [{ ...reviewed, status: 'COMMITTED' }, { ...goal, status: 'APPROVED' }]) {
      expect(await page(run)).toMatchObject({ ok: false, error: { kind: 'decode', message: expect.stringContaining('status has unknown value') } })
    }
    expect(await page({ ...reviewed, lane: 'librarian_exact' }))
      .toMatchObject({ ok: false, error: { kind: 'decode', message: expect.stringContaining('verifier_exact') } })
  })
})
