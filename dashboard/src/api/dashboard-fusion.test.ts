import { afterEach, describe, expect, it, vi } from 'vitest'
import {
  fetchFusionRunDetailGql,
  fetchFusionRunsGql,
  mapFusionRunDetailResult,
  mapFusionRunsSnapshot,
} from './dashboard-fusion'

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })
}

afterEach(() => {
  vi.restoreAllMocks()
})

describe('api/dashboard-fusion GraphQL Relay readers', () => {
  it('maps Query.fusionRuns snapshot with replay counters, historical evidence, and failed attribution', () => {
    const res = mapFusionRunsSnapshot({
      generatedAt: '2026-12-15T00:00:00Z',
      count: 2,
      replay: { status: 'COMPLETE', linesRead: 10, malformedLines: 1, droppedRunning: 0 },
      historicalEvidence: [
        { runId: 'run-old', postId: 'post-old', title: 'Historical', createdAt: 1_700_000_000 },
      ],
      runs: [
        {
          runId: 'run-1',
          keeper: 'sangsu',
          preset: 'panel',
          topology: 'JUDGE_OF_JUDGES',
          startedAt: 100,
          finishedAt: 112,
          stage: 'COMPLETED',
          status: 'COMPLETED',
          error: null,
          failureCode: null,
        },
        {
          runId: 'run-2',
          keeper: 'sangsu',
          preset: 'panel',
          topology: 'REFINE',
          startedAt: 200,
          finishedAt: 205,
          stage: 'FAILED',
          status: 'FAILED',
          error: 'provider timeout',
          failureCode: 'timeout',
        },
      ],
    })
    expect(res.ok).toBe(true)
    if (!res.ok) return
    expect(res.value.count).toBe(2)
    expect(res.value.replay).toEqual({
      status: 'complete',
      linesRead: 10,
      malformedLines: 1,
      droppedRunning: 0,
    })
    expect(res.value.historicalEvidence).toEqual([
      { runId: 'run-old', postId: 'post-old', title: 'Historical', createdAt: 1_700_000_000 },
    ])
    expect(res.value.runs[0]).toMatchObject({
      runId: 'run-1',
      topology: 'judge_of_judges',
      status: 'completed',
      stage: 'completed',
      finishedAt: 112,
    })
    expect(res.value.runs[1]).toMatchObject({
      runId: 'run-2',
      topology: 'refine',
      status: 'failed',
      stage: 'failed',
      error: 'provider timeout',
      failureCode: 'timeout',
    })
  })

  it('rejects duplicate runIds, count mismatches, and unknown enum values fail-closed', () => {
    const dup = mapFusionRunsSnapshot({
      generatedAt: '2026-12-15T00:00:00Z',
      count: 2,
      replay: { status: 'ABSENT', linesRead: null, malformedLines: null, droppedRunning: null },
      historicalEvidence: [],
      runs: [
        {
          runId: 'dup', keeper: 'k', preset: 'p', topology: 'SIMPLE',
          startedAt: 1, finishedAt: null, stage: 'PANEL', status: 'RUNNING', error: null, failureCode: null,
        },
        {
          runId: 'dup', keeper: 'k', preset: 'p', topology: 'SIMPLE',
          startedAt: 2, finishedAt: null, stage: 'PANEL', status: 'RUNNING', error: null, failureCode: null,
        },
      ],
    })
    expect(dup.ok).toBe(false)

    const badTopo = mapFusionRunsSnapshot({
      generatedAt: '2026-12-15T00:00:00Z',
      count: 1,
      replay: { status: 'NOT_REPLAYED', linesRead: null, malformedLines: null, droppedRunning: null },
      historicalEvidence: [],
      runs: [{
        runId: 'r1', keeper: 'k', preset: 'p', topology: '%future added value',
        startedAt: 1, finishedAt: null, stage: 'PANEL', status: 'RUNNING', error: null, failureCode: null,
      }],
    })
    expect(badTopo.ok).toBe(false)
  })

  it('maps Query.fusionRun detail union (Found, InvalidId, NotFound, and %other)', () => {
    const found = mapFusionRunDetailResult({
      __typename: 'FusionRunDetailFound',
      generatedAt: '2026-12-15T00:00:00Z',
      run: {
        runId: 'run-1',
        keeper: 'sangsu',
        preset: 'panel',
        roster: { judgeRoute: 'claude', panelRoutes: ['a', 'b'] },
        topology: 'SIMPLE',
        startedAt: 100,
        finishedAt: 110,
        status: 'COMPLETED',
        stage: 'COMPLETED',
        progress: { panelExpected: 2, panelAnswered: 2, panelFailed: 0 },
        decision: 'approve',
        summary: 'All agreed',
        error: null,
        failureCode: null,
      },
      evidence: {
        status: 'RECORDED',
        post: {
          postId: 'post-1',
          author: 'sangsu',
          title: 'Fusion Evidence',
          body: 'Summary body',
          postKind: 'AUTOMATION',
          visibility: 'INTERNAL',
          audience: { kind: 'BROADCAST', targets: [] },
          createdAt: 110,
          contentUpdatedAt: 110,
          updatedAt: 110,
          expiresAt: 0,
          votesUp: 0,
          votesDown: 0,
          replyCount: 0,
          pinned: false,
          hearth: 'general',
          threadId: null,
          classificationReason: null,
          attachmentIds: [],
          origin: { turnRef: null, source: 'fusion', fusionRunId: 'run-1', fusionProducer: 'panel' },
          closed: null,
          metaJson: '{"score":1}',
        },
      },
    })
    expect(found.ok).toBe(true)
    if (found.ok) {
      expect(found.value).toMatchObject({
        generated_at: '2026-12-15T00:00:00Z',
        run: {
          run_id: 'run-1',
          topology: 'simple',
          status: 'completed',
          decision: 'approve',
        },
        evidence: {
          status: 'recorded',
          post: {
            id: 'post-1',
            post_kind: 'automation',
            visibility: 'internal',
            meta: { score: 1 },
          },
        },
      })
    }

    const invalid = mapFusionRunDetailResult({
      __typename: 'FusionRunDetailInvalidId',
      message: 'invalid run id',
    })
    expect(invalid.ok).toBe(false)
    if (!invalid.ok) {
      expect(invalid.error.status).toBe(400)
      expect(invalid.error.message).toBe('invalid run id')
    }

    const notFound = mapFusionRunDetailResult({
      __typename: 'FusionRunDetailNotFound',
      runId: 'missing',
      message: 'run not found',
      historicalEvidence: null,
    })
    expect(notFound.ok).toBe(false)
    if (!notFound.ok) {
      expect(notFound.error.status).toBe(404)
      expect(notFound.error.message).toBe('run not found')
    }

    const other = mapFusionRunDetailResult({ __typename: '%other' })
    expect(other.ok).toBe(false)
    if (!other.ok) {
      expect(other.error.kind).toBe('decode')
    }
  })

  it('sends compact GET /graphql URLs (<= 2000B) for both fusionRuns and fusionRun', async () => {
    const seenUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      seenUrls.push(url)
      if (url.includes('DashboardFusionRunDetailQuery')) {
        return jsonResponse({
          data: {
            fusionRun: {
              __typename: 'FusionRunDetailNotFound',
              runId: 'run-404',
              message: 'not found',
              historicalEvidence: null,
            },
          },
        })
      }
      return jsonResponse({
        data: {
          fusionRuns: {
            generatedAt: '2026-12-15T00:00:00Z',
            count: 0,
            replay: { status: 'NOT_REPLAYED', linesRead: null, malformedLines: null, droppedRunning: null },
            historicalEvidence: [],
            runs: [],
          },
        },
      })
    }) as typeof fetch

    const listRes = await fetchFusionRunsGql()
    expect(listRes.ok).toBe(true)
    const detailRes = await fetchFusionRunDetailGql('run-404')
    expect(detailRes.ok).toBe(false)
    expect(seenUrls).toHaveLength(2)
    for (const url of seenUrls) {
      expect(url.startsWith('/graphql?query=')).toBe(true)
      expect(new TextEncoder().encode(url).byteLength).toBeLessThanOrEqual(2000)
    }
  })
})
