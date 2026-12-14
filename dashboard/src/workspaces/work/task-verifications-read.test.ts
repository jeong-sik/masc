import { afterEach, describe, expect, it, vi } from 'vitest'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import {
  fetchTaskVerifications,
  mapTaskVerificationsResponse,
  mapVerificationReview,
  type RelayTaskVerificationReview,
  type RelayTaskVerificationRow,
} from './task-verifications-read'

const originalFetch = globalThis.fetch

afterEach(() => {
  globalThis.fetch = originalFetch
  resetRelayEnvironmentForTest()
})

function makeRow(overrides: Partial<RelayTaskVerificationRow> = {}): RelayTaskVerificationRow {
  return {
    requestId: 'vr-1',
    taskId: 'task-1',
    taskTitle: 'Standalone fix',
    createdAt: '2026-11-25T01:00:00Z',
    submittedBy: 'sangsu',
    completionContract: ['Replay the corrected handoff'],
    requiredArtifacts: ['handoff-log.txt'],
    submittedEvidence: ['artifact:captured-handoff'],
    requiredArtifactsError: null,
    submittedEvidenceError: null,
    evidenceProjectionError: null,
    review: {
      state: 'REJECTED',
      detail: 'Missing regression test',
      actor: 'code-reviewer',
    },
    ...overrides,
  }
}

describe('mapVerificationReview', () => {
  it('maps every VerificationReviewState member exhaustively', () => {
    const cases: readonly [RelayTaskVerificationReview['state'], ReturnType<typeof mapVerificationReview>][] = [
      ['UNOBSERVED', { kind: 'unobserved', detail: 'd' }],
      ['RUNNING', { kind: 'running', detail: 'd' }],
      ['EXECUTION_PENDING', { kind: 'execution_pending', detail: 'd' }],
      ['APPROVED', { kind: 'approved', detail: 'd' }],
      ['REJECTED', { kind: 'rejected', detail: 'd' }],
      ['SUPERSEDED', { kind: 'superseded', detail: 'd' }],
      ['UNAVAILABLE', { kind: 'stopped', cause: 'unavailable', detail: 'd' }],
      ['NOT_REVIEWED', { kind: 'stopped', cause: 'not_reviewed', detail: 'd' }],
      ['COMMIT_FAILED', { kind: 'stopped', cause: 'commit_failed', detail: 'd' }],
      ['EXECUTION_REPAIR_REQUIRED', { kind: 'stopped', cause: 'execution_repair_required', detail: 'd' }],
      ['FAILED', { kind: 'stopped', cause: 'failed', detail: 'd' }],
      ['CANCELLED', { kind: 'stopped', cause: 'cancelled', detail: 'd' }],
    ]
    for (const [state, expected] of cases) {
      expect(mapVerificationReview({ state, detail: ' d ', actor: 'bot' })).toEqual(expected)
    }
  })

  it('preserves future enum members as unrecognized and handles absent/empty reviews', () => {
    expect(mapVerificationReview(null)).toEqual({ kind: 'absent' })
    expect(mapVerificationReview(undefined)).toEqual({ kind: 'absent' })
    expect(mapVerificationReview({
      state: '   ' as unknown as RelayTaskVerificationReview['state'],
      detail: '',
      actor: '',
    })).toEqual({ kind: 'absent' })
    expect(mapVerificationReview({
      state: 'FUTURE_STATE' as RelayTaskVerificationReview['state'],
      detail: 'new backend state',
      actor: 'bot',
    })).toEqual({ kind: 'unrecognized', state: 'FUTURE_STATE', detail: 'new backend state' })
  })
})

describe('mapTaskVerificationsResponse', () => {
  it('maps total, truncated, unreadableTotal, rows, and filters mismatched/malformed rows', () => {
    const res = mapTaskVerificationsResponse({
      verificationRequests: {
        total: 12,
        truncated: true,
        backlogError: null,
        backlogRecovery: 'retry',
        awaitingUnresolvedTotal: 2,
        unreadableTotal: 3,
        requests: [
          makeRow(),
          makeRow({ requestId: 'vr-other', taskId: 'task-other' }),
          makeRow({ requestId: '   ', taskId: 'task-1' }),
        ],
      },
    }, 'task-1')

    expect(res.ok).toBe(true)
    if (!res.ok) return
    expect(res.value.coverage).toEqual({
      backlogError: null,
      backlogRecovery: 'retry',
      unreadableTotal: 3,
      unresolvedTotal: 2,
      total: 12,
      truncated: true,
    })
    expect(res.value.malformedRows).toBe(2)
    expect(res.value.rows).toHaveLength(1)
    expect(res.value.rows[0]).toEqual({
      requestId: 'vr-1',
      taskId: 'task-1',
      taskTitle: 'Standalone fix',
      submittedBy: 'sangsu',
      createdAt: '2026-11-25T01:00:00Z',
      completionContract: { kind: 'reported', lines: ['Replay the corrected handoff'] },
      requiredArtifacts: { kind: 'reported', lines: ['handoff-log.txt'] },
      submittedEvidence: { kind: 'reported', lines: ['artifact:captured-handoff'] },
      evidenceProjectionError: null,
      review: { kind: 'rejected', detail: 'Missing regression test' },
    })
  })

  it('preserves explicit requiredArtifactsError without masking confirmed empty submittedEvidence', () => {
    const res = mapTaskVerificationsResponse({
      verificationRequests: {
        total: 1,
        truncated: false,
        backlogError: null,
        backlogRecovery: null,
        awaitingUnresolvedTotal: null,
        unreadableTotal: 0,
        requests: [
          makeRow({
            requiredArtifacts: [],
            requiredArtifactsError: 'artifact index unreadable',
            submittedEvidence: [],
            submittedEvidenceError: null,
            evidenceProjectionError: 'artifact index unreadable',
          }),
        ],
      },
    }, 'task-1')

    expect(res.ok).toBe(true)
    if (!res.ok) return
    expect(res.value.rows[0]?.requiredArtifacts).toEqual({
      kind: 'unavailable',
      reason: 'artifact index unreadable',
    })
    expect(res.value.rows[0]?.submittedEvidence).toEqual({ kind: 'reported', lines: [] })
    expect(res.value.rows[0]?.evidenceProjectionError).toBeNull()
  })

  it('falls back to aggregate evidenceProjectionError when per-field errors are omitted', () => {
    const row = makeRow({
      requiredArtifacts: [],
      submittedEvidence: ['artifact:report.txt'],
      evidenceProjectionError: 'legacy projection error',
    })
    const legacyRow = { ...row } as Record<string, unknown>
    delete legacyRow.requiredArtifactsError
    delete legacyRow.submittedEvidenceError

    const res = mapTaskVerificationsResponse({
      verificationRequests: {
        total: 1,
        truncated: false,
        backlogError: null,
        backlogRecovery: null,
        awaitingUnresolvedTotal: null,
        unreadableTotal: 0,
        requests: [legacyRow as unknown as RelayTaskVerificationRow],
      },
    }, 'task-1')

    expect(res.ok).toBe(true)
    if (!res.ok) return
    expect(res.value.rows[0]?.requiredArtifacts).toEqual({ kind: 'unavailable', reason: null })
    expect(res.value.rows[0]?.submittedEvidence).toEqual({ kind: 'reported', lines: ['artifact:report.txt'] })
    expect(res.value.rows[0]?.evidenceProjectionError).toBe('legacy projection error')
  })

  it('normalizes negative/non-integer counts to null and rejects missing verificationRequests', () => {
    const negRes = mapTaskVerificationsResponse({
      verificationRequests: {
        total: -1,
        truncated: false,
        backlogError: null,
        backlogRecovery: null,
        awaitingUnresolvedTotal: 1.5,
        unreadableTotal: -3,
        requests: [],
      },
    }, 'task-1')
    expect(negRes.ok).toBe(true)
    if (negRes.ok) {
      expect(negRes.value.coverage.total).toBeNull()
      expect(negRes.value.coverage.unresolvedTotal).toBeNull()
      expect(negRes.value.coverage.unreadableTotal).toBeNull()
    }

    const missingRes = mapTaskVerificationsResponse(null, 'task-1')
    expect(missingRes.ok).toBe(false)
    if (!missingRes.ok) {
      expect(missingRes.error.kind).toBe('decode')
      expect(missingRes.error.message).toBe('응답에 검증 이력이 없습니다')
    }
  })
})

describe('fetchTaskVerifications', () => {
  it('fetches via GET /graphql TaskVerificationsReadQuery without hitting legacy REST', async () => {
    const seenUrls: string[] = []
    globalThis.fetch = vi.fn(async (input: RequestInfo | URL) => {
      const url = String(input)
      seenUrls.push(url)
      return new Response(JSON.stringify({
        data: {
          verificationRequests: {
            total: 5,
            truncated: true,
            backlogError: null,
            backlogRecovery: null,
            awaitingUnresolvedTotal: null,
            unreadableTotal: 0,
            requests: [makeRow({ taskId: 'task-42', requestId: 'vr-42' })],
          },
        },
      }), { status: 200, headers: { 'content-type': 'application/json' } })
    }) as typeof fetch

    const res = await fetchTaskVerifications('task-42')
    expect(res.ok).toBe(true)
    if (res.ok) {
      expect(res.value.coverage.total).toBe(5)
      expect(res.value.coverage.truncated).toBe(true)
      expect(res.value.rows).toHaveLength(1)
      expect(res.value.rows[0]?.requestId).toBe('vr-42')
    }
    expect(seenUrls).toHaveLength(1)
    expect(seenUrls[0]).toContain('/graphql?')
    expect(seenUrls[0]).toContain('operationName=TaskVerificationsReadQuery')
    expect(decodeURIComponent(seenUrls[0]!)).toContain('"taskId":"task-42"')
    expect(seenUrls[0]!.length).toBeLessThanOrEqual(7500)
    expect(seenUrls.some((u) => u.includes('/api/v1/verification/requests'))).toBe(false)
  })

  it('surfaces GraphQL denial/transport errors cleanly', async () => {
    globalThis.fetch = vi.fn(async () => new Response(JSON.stringify({
      data: null,
      errors: [{ message: 'verification requests unavailable: disk offline' }],
    }), { status: 200, headers: { 'content-type': 'application/json' } })) as typeof fetch

    const res = await fetchTaskVerifications('task-42')
    expect(res.ok).toBe(false)
    if (!res.ok) {
      expect(res.error.message).toContain('verification requests unavailable: disk offline')
    }
  })
})
