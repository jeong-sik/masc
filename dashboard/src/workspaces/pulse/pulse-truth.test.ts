import { describe, expect, it } from 'vitest'
import { GoalSourceUnavailableError } from '../../api/dashboard-goals'
import {
  mapRelayPulseBoardPosts,
  mapRelayPulseGoals,
  mapRelayPulseKeeperAsks,
  mapRelayPulseShell,
  mapRelayPulseWorldMemory,
  mapRelayRuntimeMetrics24h,
  pulseApprovalsOf,
} from './pulse-data'
import { buildAttentionQueue, formatApprovalExpiry } from './pulse-model'

const NOW = 1_700_000_000

const UNAVAILABLE_QUEUE = {
  state: 'unavailable',
  code: 'reset_required',
  title: 'Gate durable queue unavailable · runtime reset required',
  operator_detail: 'pending.jsonl line 3 unreadable',
  severity: 'bad',
  icon: '!',
}

describe('mapRelayPulseGoals', () => {
  it('an unavailable approval queue is not zero approvals', () => {
    const decoded = mapRelayPulseGoals({
      __typename: 'ApprovalQueueUnavailable',
      title: UNAVAILABLE_QUEUE.title,
      operatorDetail: UNAVAILABLE_QUEUE.operator_detail,
    })
    expect(decoded).toEqual({
      state: 'approval_queue_unavailable',
      title: UNAVAILABLE_QUEUE.title,
      detail: UNAVAILABLE_QUEUE.operator_detail,
    })
  })

  it('rejects an unknown GoalsResult union member', () => {
    expect(() => mapRelayPulseGoals({ __typename: '%future added value' })).toThrow()
  })

  it('throws the goal source failure instead of reading it as an empty list', () => {
    expect(() =>
      mapRelayPulseGoals({ __typename: 'GoalTaskLinksUnavailable', detail: 'links unreadable' }),
    ).toThrow(GoalSourceUnavailableError)
  })

  it('maps GoalsSnapshot pending approvals, task counts, and keepers', () => {
    const decoded = mapRelayPulseGoals({
      __typename: 'GoalsSnapshot',
      pendingApprovalsTotal: 3,
      goals: [{
        goalId: 'g-1',
        title: 'Primary',
        phase: { kind: 'EXECUTING' },
        updatedAt: '2026-12-07T00:00:00Z',
        linkedTaskSummary: { total: 4, done: 2, awaitingVerification: 1 },
        pendingApprovalCount: 3,
        linkedKeeperNames: ['alpha', '  ', 'beta'],
      }],
    })
    expect(decoded.state).toBe('ready')
    if (decoded.state === 'ready') {
      expect(decoded.pending_approval_total).toBe(3)
      expect(decoded.goals).toHaveLength(1)
      expect(decoded.goals[0]!.pending_approval_count).toBe(3)
      expect(decoded.goals[0]!.task_count).toBe(4)
      expect(decoded.goals[0]!.task_done_count).toBe(2)
      expect(decoded.goals[0]!.awaiting_verification_count).toBe(1)
      expect(decoded.goals[0]!.linked_keeper_names).toEqual(['alpha', 'beta'])
      expect(decoded.goals[0]!.sub_goal_count).toBe(0)
    }
  })

  it('keeps an unknown phase enum token as null instead of Executing', () => {
    const decoded = mapRelayPulseGoals({
      __typename: 'GoalsSnapshot',
      pendingApprovalsTotal: 0,
      goals: [{
        goalId: 'g-1',
        title: 'Future phase',
        phase: { kind: '%future added value' },
        updatedAt: '2026-12-07T00:00:00Z',
        linkedTaskSummary: { total: 0, done: 0, awaitingVerification: 0 },
        pendingApprovalCount: 0,
        linkedKeeperNames: [],
      }],
    })
    expect(decoded.state === 'ready' && decoded.goals[0]!.phase).toBeNull()
  })
})

describe('tool approvals', () => {
  it('keeps because and timeout, and an empty because as null', () => {
    const decoded = pulseApprovalsOf([
      { approvalId: 'ap', toolCallId: 'tc', keeper: 'k', tool: 'bash', args: '{}', question: 'Run?', because: 'writes outside sandbox', askedAt: NOW - 30, timeoutSec: 300, revision: 'ap:1' },
      { approvalId: 'ap2', toolCallId: 'tc2', keeper: 'k', tool: 'bash', args: '{}', question: 'Run?', because: '', askedAt: NOW - 30, timeoutSec: 600, revision: 'ap2:1' },
    ])
    expect(decoded.map((d) => [d.because, d.timeout_sec])).toEqual([['writes outside sandbox', 300], [null, 600]])
  })

  it('shows why a call was held and when it times out', () => {
    const [item] = buildAttentionQueue({
      approvals: [{ approval_id: 'ap', keeper: 'k', tool_call_id: 'tc', tool: 'bash', question: 'Run?', because: 'writes outside sandbox', asked_at: NOW - 30, timeout_sec: 300 }],
      asks: [],
      keepers: [],
    })
    expect(item!.detail).toContain('writes outside sandbox')
    expect(item!.sinceSec).toBe(NOW - 30)
    expect(item!.expiresAtSec).toBe(NOW + 270)
    expect(formatApprovalExpiry(-5)).toBe('만료 시각 지남')
  })

  it('leaves the timeout unknown when asked_at or timeout_sec is missing', () => {
    const [item] = buildAttentionQueue({
      approvals: [{ approval_id: 'ap', keeper: 'k', tool_call_id: 'tc', tool: 'bash', question: 'Run?', because: null, asked_at: NOW - 30, timeout_sec: null }],
      asks: [],
      keepers: [],
    })
    expect(item!.expiresAtSec).toBeNull()
    expect(item!.detail).toBe('Run?')
  })
})

describe('mapRelayRuntimeMetrics24h', () => {
  it('maps RuntimeMetricsReady with buckets, cachedInput, and skips blank runtimeIds', () => {
    const res = mapRelayRuntimeMetrics24h({
      __typename: 'RuntimeMetricsReady',
      observedAt: NOW,
      windowMinutes: 1440,
      bucketMinutes: 60,
      attributedEntries: 10,
      attributedReadings: 9,
      unattributedEntries: 1,
      runtimes: [
        {
          runtimeId: '   ',
          entryCount: 1,
          readingCount: 1,
          errorCount: 0,
          totalInputTokens: 10,
          totalOutputTokens: 5,
          cachedInput: null,
          totalCostUsd: 0.01,
          p50LatencyMs: 100,
          p95LatencyMs: 200,
          buckets: [],
        },
        {
          runtimeId: ' openai.gpt-5 ',
          entryCount: 10,
          readingCount: 9,
          errorCount: 1,
          totalInputTokens: 10_000,
          totalOutputTokens: 2_500,
          cachedInput: { inputTokens: 8_000, cacheReadTokens: 4_000, sampleCount: 6 },
          totalCostUsd: 2.34,
          p50LatencyMs: 750,
          p95LatencyMs: 1400,
          buckets: [
            {
              tsStart: NOW - 3600,
              entryCount: 4,
              errorCount: 0,
              inputTokens: 4_000,
              outputTokens: 1_000,
              cacheReadTokens: 2_000,
              cachedInput: { inputTokens: 4_000, cacheReadTokens: 2_000, sampleCount: 3 },
            },
          ],
        },
      ],
    })
    expect(res.ok).toBe(true)
    if (res.ok && res.value.state === 'ready') {
      expect(res.value.windowMinutes).toBe(1440)
      expect(res.value.bucketMinutes).toBe(60)
      expect(res.value.attributedReadings).toBe(9)
      expect(res.value.runtimes).toHaveLength(1)
      expect(res.value.runtimes[0]).toEqual({
        runtime_id: 'openai.gpt-5',
        entry_count: 10,
        reading_count: 9,
        error_count: 1,
        total_input_tokens: 10_000,
        total_output_tokens: 2_500,
        cached_input: { input_tokens: 8_000, cache_read_tokens: 4_000, sample_count: 6 },
        total_cost_usd: 2.34,
        p50_latency_ms: 750,
        p95_latency_ms: 1400,
        buckets: [{
          ts_start: NOW - 3600,
          entry_count: 4,
          error_count: 0,
          input_tokens: 4_000,
          output_tokens: 1_000,
          cache_read_tokens: 2_000,
          cached_input: { input_tokens: 4_000, cache_read_tokens: 2_000, sample_count: 3 },
        }],
      })
    }
  })

  it('maps every RuntimeMetricsUnavailableCause variant and fails closed on unknown union/enum tokens', () => {
    expect(mapRelayRuntimeMetrics24h({ __typename: 'RuntimeMetricsUnavailable', cause: 'DIRECTORY_UNAVAILABLE' })).toEqual({
      ok: true,
      value: { state: 'unavailable', reason: 'directory_unavailable' },
    })
    expect(mapRelayRuntimeMetrics24h({ __typename: 'RuntimeMetricsUnavailable', cause: 'FILES_UNREADABLE' })).toEqual({
      ok: true,
      value: { state: 'unavailable', reason: 'files_unreadable' },
    })
    expect(mapRelayRuntimeMetrics24h({ __typename: 'RuntimeMetricsUnavailable', cause: 'ROWS_INVALID' })).toEqual({
      ok: true,
      value: { state: 'unavailable', reason: 'rows_invalid' },
    })
    const unknownCause = mapRelayRuntimeMetrics24h({ __typename: 'RuntimeMetricsUnavailable', cause: '%future added value' })
    expect(unknownCause.ok).toBe(false)
    if (!unknownCause.ok) expect(unknownCause.error.code).toBe('invalid_runtime_metrics')

    const unknownBranch = mapRelayRuntimeMetrics24h({ __typename: '%other' })
    expect(unknownBranch.ok).toBe(false)
    if (!unknownBranch.ok) expect(unknownBranch.error.code).toBe('invalid_runtime_metrics')

    const empty = mapRelayRuntimeMetrics24h(null)
    expect(empty.ok).toBe(false)
  })
})

describe('mapRelayPulseWorldMemory', () => {
  it('maps AVAILABLE with digest, AVAILABLE without digest, and MISSING with exact REST parity', () => {
    const withDigest = mapRelayPulseWorldMemory({
      state: 'AVAILABLE',
      digest: { text: 'Daily briefing', wikiCount: 14, artifactCount: 7 },
      claims: [{ claimId: 'c1' }, { claimId: 'c2' }],
      conflicts: [{ fromFactId: 'f1' }],
    })
    expect(withDigest).toEqual({
      ok: true,
      value: {
        source: 'world_memory_db',
        ledger_state: 'available',
        claims_count: 2,
        facts_count: 2,
        conflicts_count: 1,
        briefing_status: 'current',
        briefing_text: 'Daily briefing',
        wiki_count: 14,
        artifact_count: 7,
      },
    })

    const noDigest = mapRelayPulseWorldMemory({
      state: 'AVAILABLE',
      digest: null,
      claims: [{ claimId: 'c1' }],
      conflicts: [],
    })
    expect(noDigest).toEqual({
      ok: true,
      value: {
        source: 'world_memory_db',
        ledger_state: 'available',
        claims_count: 1,
        facts_count: 1,
        conflicts_count: 0,
        briefing_status: 'missing',
        briefing_text: null,
        wiki_count: 0,
        artifact_count: 0,
      },
    })

    const missing = mapRelayPulseWorldMemory({
      state: 'MISSING',
      digest: null,
      claims: [],
      conflicts: [],
    })
    expect(missing).toEqual({
      ok: true,
      value: {
        source: 'world_memory_db',
        ledger_state: 'missing',
        claims_count: 0,
        facts_count: 0,
        conflicts_count: 0,
        briefing_status: 'missing',
        briefing_text: null,
        wiki_count: null,
        artifact_count: null,
      },
    })
  })

  it('fails closed on unknown WorldMemoryState or null payload', () => {
    const unknown = mapRelayPulseWorldMemory({
      state: '%future added value',
      digest: null,
      claims: [],
      conflicts: [],
    })
    expect(unknown.ok).toBe(false)
    if (!unknown.ok) expect(unknown.error.code).toBe('invalid_world_memory')

    const missingPayload = mapRelayPulseWorldMemory(null)
    expect(missingPayload.ok).toBe(false)
  })
})

describe('mapRelayPulseShell', () => {
  it('maps full DashboardShell fields including counts, scorecard24h, and groups', () => {
    const res = mapRelayPulseShell({
      generatedAt: '2026-12-07T00:00:00Z',
      status: { project: 'masc', version: '0.12.0' },
      counts: {
        agents: 1,
        tasks: 12,
        tasksDone24h: 4,
        keepers: 3,
        configuredKeepers: 5,
        totalRuntimes: 4,
      },
      scorecard24h: {
        tasksDone24h: 4,
        tasksAwaitingVerification: 2,
        tasksInProgress: 3,
        unansweredRejections: 1,
        oldestUnansweredRejectionAt: '2026-12-06T22:00:00Z',
        turns24h: 320,
        verificationsPassed24h: 7,
        verificationsRejected24h: 2,
        goalsCompleted24h: 1,
      },
      groups: [
        { group: 'Core', keeperCount: 2, keepers: ['alpha', 'beta'] },
        { group: null, keeperCount: 1, keepers: ['gamma'] },
      ],
    })
    expect(res).toEqual({
      ok: true,
      value: {
        generated_at: '2026-12-07T00:00:00Z',
        project: 'masc',
        version: '0.12.0',
        counts: {
          agents: 1,
          tasks: 12,
          tasks_done_24h: 4,
          keepers: 3,
          configured_keepers: 5,
          total_runtimes: 4,
        },
        scorecard: {
          tasks_done_24h: 4,
          tasks_awaiting_verification: 2,
          tasks_in_progress: 3,
          unanswered_rejections: 1,
          oldest_unanswered_rejection_at: '2026-12-06T22:00:00Z',
          turns_24h: 320,
          verifications_passed_24h: 7,
          verifications_rejected_24h: 2,
          goals_completed_24h: 1,
        },
        groups: [
          { group: 'Core', keeper_count: 2, keepers: ['alpha', 'beta'] },
          { group: null, keeper_count: 1, keepers: ['gamma'] },
        ],
      },
    })
  })

  it('keeps all scorecard fields null when scorecard24h is null and fails closed on invalid groups or null shell', () => {
    const noScorecard = mapRelayPulseShell({
      generatedAt: '2026-12-07T00:00:00Z',
      status: { project: 'masc', version: null },
      counts: { agents: 0, tasks: 0, tasksDone24h: 0, keepers: 0, configuredKeepers: 0, totalRuntimes: 0 },
      scorecard24h: null,
      groups: [],
    })
    expect(noScorecard.ok).toBe(true)
    if (noScorecard.ok) {
      expect(noScorecard.value.scorecard.unanswered_rejections).toBeNull()
      expect(noScorecard.value.scorecard.oldest_unanswered_rejection_at).toBeNull()
      expect(noScorecard.value.scorecard.turns_24h).toBeNull()
    }

    const mismatchedGroup = mapRelayPulseShell({
      generatedAt: '2026-12-07T00:00:00Z',
      status: { project: 'masc', version: null },
      counts: { agents: 0, tasks: 0, tasksDone24h: 0, keepers: 0, configuredKeepers: 0, totalRuntimes: 0 },
      scorecard24h: null,
      groups: [{ group: 'Core', keeperCount: 2, keepers: ['alpha'] }],
    })
    expect(mismatchedGroup.ok).toBe(false)
    if (!mismatchedGroup.ok) expect(mismatchedGroup.error.code).toBe('invalid_dashboard_shell')

    const blankGroupName = mapRelayPulseShell({
      generatedAt: '2026-12-07T00:00:00Z',
      status: { project: 'masc', version: null },
      counts: { agents: 0, tasks: 0, tasksDone24h: 0, keepers: 0, configuredKeepers: 0, totalRuntimes: 0 },
      scorecard24h: null,
      groups: [{ group: '   ', keeperCount: 1, keepers: ['alpha'] }],
    })
    expect(blankGroupName.ok).toBe(false)

    expect(mapRelayPulseShell(null).ok).toBe(false)
  })
})

describe('mapRelayPulseBoardPosts', () => {
  it('maps posts with metaJson succession_parent_id, handles malformed metaJson gracefully, and skips blank ids', () => {
    const res = mapRelayPulseBoardPosts({
      posts: [
        {
          postId: '  ',
          title: 'Ignored',
          body: 'Blank postId',
          author: 'alpha',
          hearth: null,
          createdAtIso: '2026-12-07T00:00:00Z',
          replyCount: 0,
          metaJson: null,
        },
        {
          postId: 'p-1',
          title: 'Succession note',
          body: 'Continuing from @alpha',
          author: 'beta',
          hearth: 'ops',
          createdAtIso: '2026-12-07T01:00:00Z',
          replyCount: 3,
          metaJson: JSON.stringify({ succession_parent_id: 'p-0' }),
        },
        {
          postId: 'p-2',
          title: 'Corrupt meta',
          body: 'Still readable',
          author: 'gamma',
          hearth: null,
          createdAtIso: '2026-12-07T02:00:00Z',
          replyCount: 0,
          metaJson: '{not valid json',
        },
      ],
    })
    expect(res).toEqual({
      ok: true,
      value: [
        {
          id: 'p-1',
          title: 'Succession note',
          body: 'Continuing from @alpha',
          author: 'beta',
          hearth: 'ops',
          created_at: '2026-12-07T01:00:00Z',
          reply_count: 3,
          mentions: [],
          succession_parent_id: 'p-0',
        },
        {
          id: 'p-2',
          title: 'Corrupt meta',
          body: 'Still readable',
          author: 'gamma',
          hearth: null,
          created_at: '2026-12-07T02:00:00Z',
          reply_count: 0,
          mentions: [],
          succession_parent_id: null,
        },
      ],
    })
    expect(mapRelayPulseBoardPosts(null).ok).toBe(false)
  })
})

describe('mapRelayPulseKeeperAsks', () => {
  it('maps open asks, filters answered/withdrawn asks, falls back on empty prompts, and preserves question counts', () => {
    const res = mapRelayPulseKeeperAsks({
      __typename: 'KeeperAsksList',
      asks: [
        {
          askId: 'ask-open-1',
          keeper: 'alpha',
          askedAt: NOW - 120,
          questions: [{ prompt: '   ' }, { prompt: 'Approve deploy?' }],
          resolution: { __typename: 'KeeperAskOpen', open: true },
        },
        {
          askId: 'ask-open-empty',
          keeper: 'beta',
          askedAt: NOW - 60,
          questions: [],
          resolution: { __typename: 'KeeperAskOpen', open: true },
        },
        {
          askId: 'ask-answered',
          keeper: 'gamma',
          askedAt: NOW - 300,
          questions: [{ prompt: 'Done?' }],
          resolution: { __typename: 'KeeperAskAnswered', answeredAt: NOW - 10 },
        },
        {
          askId: 'ask-withdrawn',
          keeper: 'delta',
          askedAt: NOW - 400,
          questions: [{ prompt: 'Nevermind' }],
          resolution: { __typename: 'KeeperAskWithdrawn', withdrawnAt: NOW - 20 },
        },
      ],
    })
    expect(res).toEqual({
      ok: true,
      value: [
        {
          ask_id: 'ask-open-1',
          keeper: 'alpha',
          summary: 'Approve deploy?',
          created_at: NOW - 120,
          question_count: 2,
        },
        {
          ask_id: 'ask-open-empty',
          keeper: 'beta',
          summary: 'Keeper 응답 대기',
          created_at: NOW - 60,
          question_count: 1,
        },
      ],
    })
  })

  it('maps KeeperAsksUnavailable (retryable 503), KeeperAsksNotFound (404), and fails closed on %other union/resolution', () => {
    const unavailable = mapRelayPulseKeeperAsks({
      __typename: 'KeeperAsksUnavailable',
      detail: 'asks log unreadable',
    })
    expect(unavailable.ok).toBe(false)
    if (!unavailable.ok) {
      expect(unavailable.error).toMatchObject({
        kind: 'server',
        status: 503,
        code: 'keeper_asks_unavailable',
        message: 'asks log unreadable',
        retryable: true,
      })
    }

    const notFound = mapRelayPulseKeeperAsks({
      __typename: 'KeeperAsksNotFound',
      keeperName: 'ghost',
      detail: 'keeper has no recorded questions',
    })
    expect(notFound.ok).toBe(false)
    if (!notFound.ok) {
      expect(notFound.error).toMatchObject({
        kind: 'not_found',
        status: 404,
        code: 'keeper_asks_not_found',
        retryable: false,
      })
    }

    const unknownResult = mapRelayPulseKeeperAsks({ __typename: '%other' })
    expect(unknownResult.ok).toBe(false)
    if (!unknownResult.ok) expect(unknownResult.error.code).toBe('invalid_keeper_asks')

    const unknownResolution = mapRelayPulseKeeperAsks({
      __typename: 'KeeperAsksList',
      asks: [{
        askId: 'ask-future',
        keeper: 'alpha',
        askedAt: NOW,
        questions: [{ prompt: 'Q?' }],
        resolution: { __typename: '%other' },
      }],
    })
    expect(unknownResolution.ok).toBe(false)
    if (!unknownResolution.ok) expect(unknownResolution.error.code).toBe('invalid_keeper_asks')

    expect(mapRelayPulseKeeperAsks(null).ok).toBe(false)
  })
})
