import { fireEvent, render } from '@testing-library/react'
import { describe, expect, it } from 'vitest'
import type { ScheduledAutomationPageQuery } from '../../__generated__/ScheduledAutomationPageQuery.graphql'
import type { ScheduledAutomationDetailQuery } from '../../__generated__/ScheduledAutomationDetailQuery.graphql'
import { html } from '../../lib/html'
import {
  gqlScheduleRequest,
  gqlScheduleWake,
  gqlScheduledAutomationDetailData,
  gqlScheduledAutomationPageData,
} from '../../test-support/gate-graphql'
import {
  mapRelayScheduleDetailResult,
  mapRelayScheduleFeedResult,
  mapRelaySchedulePageResult,
  parseSchedulePagePathVars,
} from './schedule-relay'
import { ScheduleRunHistory } from './schedule-view'

type PageUnion = ScheduledAutomationPageQuery['response']['scheduledAutomation']
type DetailUnion = ScheduledAutomationDetailQuery['response']['scheduledAutomation']

describe('schedule-relay mappers', () => {
  it('parses schedule page URL query strings into GraphQL variables', () => {
    expect(parseSchedulePagePathVars('/api/v1/dashboard/scheduled-automation?active_only=true')).toEqual({
      activeOnly: true,
      payloadTarget: null,
      cursor: null,
    })
    expect(
      parseSchedulePagePathVars(
        '/api/v1/dashboard/scheduled-automation?active_only=false&payload_target=keeper%3Asangsu&cursor=cur-9',
      ),
    ).toEqual({
      activeOnly: false,
      payloadTarget: 'keeper:sangsu',
      cursor: 'cur-9',
    })
  })

  it.each([
    ['KEEPER_QUEUE', 'keeper_queue_unavailable'],
    ['SCHEDULE_LEDGER', 'schedule_ledger_unavailable'],
  ] as const)('keeps %s unread distinct from an unconsumed wake', (source, expected) => {
    const row = gqlScheduleRequest({
      runnerHold: {
        reason: { __typename: 'ScheduleHoldConsumptionUnavailable', source },
        observedAtIso: '2026-12-07T01:45:00Z',
      },
    })
    const result = mapRelaySchedulePageResult(gqlScheduledAutomationPageData([row]).scheduledAutomation as PageUnion)
    expect(result.state).toBe('available')
    if (result.state === 'available') expect(result.rows[0]?.hold?.kind).toBe(expected)
  })

  it('maps ScheduledAutomationPage across recurrences, definitions, holds, and fail-closed unknown enums', () => {
    const keeperRow = gqlScheduleRequest({
      scheduleId: 'sched-keeper',
      scheduleInstanceId: 'inst-keeper',
      status: 'SCHEDULED',
      recurrence: { __typename: 'ScheduleRecurrenceDaily', hour: 9, minute: 30, second: 0, timezone: 'Asia/Seoul' },
      definition: {
        __typename: 'ScheduleKeeperWakeDefinition',
        keeperName: 'sangsu',
        title: 'Daily check',
        message: 'Check CI',
        watch: { __typename: 'ScheduleGithubRunWatch', url: 'https://github.com/org/repo/actions/runs/1' },
        delivery: 'PATCHBAY',
        urgency: 'IMMEDIATE',
      },
      runnerHold: {
        reason: { __typename: 'ScheduleHoldWaitingUntil', untilIso: '2026-12-07T02:00:00Z' },
        observedAtIso: '2026-12-07T01:00:00Z',
      },
      keeperQueueEvidence: { status: 'MATCHED_PENDING' },
    })
    const laneRow = gqlScheduleRequest({
      scheduleId: 'sched-lane',
      scheduleInstanceId: 'inst-lane',
      status: 'CANCELLED',
      cancelledAtIso: '2026-12-07T02:00:00Z',
      cancellation: { cancelledBy: { actorId: 'op-1' }, reason: 'No longer needed' },
      recurrence: { __typename: 'ScheduleRecurrenceCron', expression: '0 9 * * 1-5', timezone: 'UTC' },
      definition: {
        __typename: 'ScheduleLaneActDefinition',
        installationId: 'quiz',
        actionJson: '{"kind":"send_quiz","topic":"math"}',
      },
      payloadKind: 'lane_act',
      payloadTarget: 'lane:quiz',
      payloadKeeperName: null,
      runnerHold: {
        reason: { __typename: 'ScheduleHoldTargetNotStarted', wait: 'NO_WORKER' },
        observedAtIso: '2026-12-07T01:30:00Z',
      },
    })
    const unknownDeliveryRow = gqlScheduleRequest({
      scheduleId: 'sched-unknown-delivery',
      scheduleInstanceId: 'inst-u',
      status: '%future added value',
      recurrence: { __typename: 'ScheduleRecurrenceInterval', intervalSec: 300 },
      definition: {
        __typename: 'ScheduleKeeperWakeDefinition',
        keeperName: 'sangsu',
        title: 'Future delivery',
        message: 'Keep read-only',
        watch: { __typename: 'ScheduleGithubChecksWatch', url: 'https://github.com/org/repo/pull/2' },
        delivery: '%future added value',
        urgency: 'NORMAL',
      },
      runnerHold: {
        reason: { __typename: 'ScheduleHoldPreviousOccurrenceUnconsumed', previousOccurrenceUnconsumed: true },
        observedAtIso: '2026-12-07T01:45:00Z',
      },
    })
    const opaqueRow = gqlScheduleRequest({
      scheduleId: 'sched-opaque',
      scheduleInstanceId: 'inst-o',
      recurrence: { __typename: 'ScheduleRecurrenceOneShot', oneShot: true },
      definition: { __typename: 'ScheduleOpaquePayloadDefinition', kind: 'custom' },
    })

    const pageData = gqlScheduledAutomationPageData([keeperRow, laneRow, unknownDeliveryRow, opaqueRow], {
      requestCount: 10,
      truncated: true,
      nextCursor: 'cur-next',
      keeperTargets: ['sangsu'],
      fsm: { activeCount: 3 },
      counts: { due: 1 },
      wakeCounts: { succeeded: 4, failed: 2 },
    }).scheduledAutomation as PageUnion

    const proj = mapRelaySchedulePageResult(pageData)
    expect(proj.state).toBe('available')
    if (proj.state !== 'available') return

    expect(proj.totalCount).toBe(10)
    expect(proj.truncated).toBe(true)
    expect(proj.nextCursor).toBe('cur-next')
    expect(proj.keeperTargets).toEqual(['sangsu'])
    expect(proj.counts).toEqual({ active: 3, due: 1, delivered: 4, terminalWithoutSuccess: 2 })

    expect(proj.rows[0]?.repeat).toEqual({ kind: 'daily', hour: 9, minute: 30, second: 0, zone: 'Asia/Seoul' })
    expect(proj.rows[0]?.definition).toEqual({
      kind: 'keeper',
      keeper: 'sangsu',
      title: 'Daily check',
      message: 'Check CI',
      watch: { field: 'until_github_run', url: 'https://github.com/org/repo/actions/runs/1' },
      delivery: 'patchbay',
      urgency: 'immediate',
    })
    expect(proj.rows[0]?.hold).toEqual({ kind: 'waiting_until', at: '2026-12-07T01:00:00.000Z' })
    expect(proj.rows[0]?.queueStatus).toBe('matched_pending')

    expect(proj.rows[1]?.status).toBe('cancelled')
    expect(proj.rows[1]?.cancellation).toEqual({
      at: '2026-12-07T02:00:00.000Z',
      by: 'op-1',
      reason: 'No longer needed',
    })
    expect(proj.rows[1]?.definition).toEqual({
      kind: 'lane',
      installation: 'quiz',
      action: { kind: 'send_quiz', topic: 'math' },
    })
    expect(proj.rows[1]?.repeat).toEqual({ kind: 'cron', expression: '0 9 * * 1-5', zone: 'UTC' })
    expect(proj.rows[1]?.hold).toEqual({ kind: 'no_worker', at: '2026-12-07T01:30:00.000Z' })

    // Unknown delivery fails closed: definition is null so edit dialog cannot strip unknown server fields.
    expect(proj.rows[2]?.definition).toBeNull()
    expect(proj.rows[2]?.message).toBe('Keep read-only')
    expect(proj.rows[2]?.status).toEqual({ kind: 'unknown', raw: '%future added value' })
    expect(proj.rows[2]?.repeat).toEqual({ kind: 'interval', seconds: 300 })
    expect(proj.rows[2]?.hold).toEqual({ kind: 'previous_occurrence_unconsumed', at: '2026-12-07T01:45:00.000Z' })

    expect(proj.rows[3]?.repeat).toEqual({ kind: 'one_shot' })
    expect(proj.rows[3]?.definition).toBeNull()
  })

  it('maps ScheduledAutomationPage error union variants fail-closed', () => {
    expect(mapRelaySchedulePageResult({ __typename: 'ScheduledAutomationInvalidCursor', detail: 'bad cursor' }))
      .toEqual({ state: 'unavailable', reason: 'bad cursor' })
    expect(mapRelaySchedulePageResult({ __typename: 'ScheduledAutomationInvalidId', detail: 'bad id' }))
      .toEqual({ state: 'unavailable', reason: 'bad id' })
    expect(mapRelaySchedulePageResult({ __typename: 'ScheduledAutomationUnavailable', detail: 'ledger offline' }))
      .toEqual({ state: 'unavailable', reason: 'ledger offline' })
    expect(mapRelaySchedulePageResult({ __typename: 'ScheduledAutomationNotFound', scheduleId: 'sched-1' }).state).toBe('unavailable')
    expect(mapRelaySchedulePageResult({ __typename: 'ScheduledAutomationDetail', scheduleId: 'sched-1' }).state).toBe('unavailable')
    expect(mapRelaySchedulePageResult({ __typename: '%other' }).state).toBe('unavailable')
    expect(mapRelaySchedulePageResult(null).state).toBe('unavailable')
  })

  it('enforces active-only unscoped feed contract and completeness in mapRelayScheduleFeedResult', () => {
    const row = gqlScheduleRequest({ scheduleId: 'sched-1' })
    const completePage = gqlScheduledAutomationPageData([row], {
      activeOnlySelector: true,
      payloadTargetSelector: null,
      pageCursor: null,
      requestCount: 1,
      truncated: false,
      nextCursor: null,
      fsm: { activeCount: 1 },
    }).scheduledAutomation as PageUnion

    const completeRes = mapRelayScheduleFeedResult(completePage)
    expect(completeRes.ok).toBe(true)
    if (completeRes.ok) {
      expect(completeRes.value.rows).toHaveLength(1)
      expect(completeRes.value.complete).toBe(true)
    }

    const truncatedPage = gqlScheduledAutomationPageData([row], {
      activeOnlySelector: true,
      requestCount: 2,
      truncated: true,
      nextCursor: 'cur-2',
      fsm: { activeCount: 2 },
    }).scheduledAutomation as PageUnion
    const truncatedRes = mapRelayScheduleFeedResult(truncatedPage)
    expect(truncatedRes.ok).toBe(true)
    if (truncatedRes.ok) {
      expect(truncatedRes.value.complete).toBe(false)
    }

    const mismatchedScope = gqlScheduledAutomationPageData([row], {
      activeOnlySelector: false,
      payloadTargetSelector: 'keeper:sangsu',
    }).scheduledAutomation as PageUnion
    const mismatchRes = mapRelayScheduleFeedResult(mismatchedScope)
    expect(mismatchRes.ok).toBe(false)
    if (!mismatchRes.ok) {
      expect(mismatchRes.error.code).toBe('schedule_scope_mismatch')
    }
  })

  it('validates detail instance, wakes, priorWakes, and error variants in mapRelayScheduleDetailResult', () => {
    const req = gqlScheduleRequest({ scheduleId: 'sched-1', scheduleInstanceId: 'inst-2' })
    const currentWake = gqlScheduleWake({
      scheduleId: 'sched-1',
      scheduleInstanceId: 'inst-2',
      attemptId: 'att-2',
      status: 'SUCCEEDED',
      settlementKind: 'ACCEPTED',
      dispatchReceipt: { kind: 'KEEPER_WAKE_ENQUEUED', rawKind: 'masc.keeper_wake.enqueued' },
      keeperReactionEvidence: {
        status: 'MATCHED_TURN_FINISHED',
        turnStartedRecordedAtIso: '2026-12-07T03:00:00Z',
        turnFinishedRecordedAtIso: '2026-12-07T03:01:00Z',
        eventQueueAckRecordedAtIso: null,
        eventQueueCancelledRecordedAtIso: null,
        turnFinishedDisposition: 'COMPLETED',
        reason: null,
      },
    })
    const priorWake = gqlScheduleWake({
      scheduleId: 'sched-1',
      scheduleInstanceId: 'inst-1',
      attemptId: 'att-1',
      status: 'FAILED',
      settlementKind: 'RETRYABLE_FAILURE',
      error: 'transient timeout',
    })

    const okDetail = gqlScheduledAutomationDetailData(req, [currentWake], [priorWake], {
      wakeRetentionPerSchedule: 25,
    }).scheduledAutomation as DetailUnion
    const okRes = mapRelayScheduleDetailResult(okDetail, 'sched-1', 'inst-2')
    expect(okRes.ok).toBe(true)
    if (okRes.ok) {
      expect(okRes.value.retention).toBe(25)
      expect(okRes.value.wakes).toHaveLength(1)
      expect(okRes.value.wakes[0]?.settlement).toBe('accepted')
      expect(okRes.value.wakes[0]?.receipt).toBe('masc.keeper_wake.enqueued')
      expect(okRes.value.wakes[0]?.reaction?.outcome).toBe('completed')
      expect(okRes.value.priorWakes).toHaveLength(1)
      expect(okRes.value.priorWakes[0]?.settlement).toBe('retryable_failure')
      expect(okRes.value.priorWakes[0]?.error).toBe('transient timeout')
    }

    const wrongInstance = mapRelayScheduleDetailResult(okDetail, 'sched-1', 'inst-stale')
    expect(wrongInstance.ok).toBe(false)
    if (!wrongInstance.ok) expect(wrongInstance.error.code).toBe('schedule_instance_mismatch')

    const badWake = gqlScheduledAutomationDetailData(
      req,
      [gqlScheduleWake({ scheduleId: 'sched-1', scheduleInstanceId: 'inst-wrong' })],
      [],
    ).scheduledAutomation as DetailUnion
    const badWakeRes = mapRelayScheduleDetailResult(badWake, 'sched-1', 'inst-2')
    expect(badWakeRes.ok).toBe(false)
    if (!badWakeRes.ok) expect(badWakeRes.error.code).toBe('schedule_wake_mismatch')

    const badPriorWake = gqlScheduledAutomationDetailData(
      req,
      [],
      [gqlScheduleWake({ scheduleId: 'sched-1', scheduleInstanceId: 'inst-2' })],
    ).scheduledAutomation as DetailUnion
    const badPriorRes = mapRelayScheduleDetailResult(badPriorWake, 'sched-1', 'inst-2')
    expect(badPriorRes.ok).toBe(false)
    if (!badPriorRes.ok) expect(badPriorRes.error.code).toBe('schedule_prior_wake_mismatch')

    const notFound = mapRelayScheduleDetailResult({ __typename: 'ScheduledAutomationNotFound', scheduleId: 'sched-1' }, 'sched-1', 'inst-2')
    expect(notFound.ok).toBe(false)
    if (!notFound.ok) expect(notFound.error.kind).toBe('not_found')

    const unavailable = mapRelayScheduleDetailResult(
      { __typename: 'ScheduledAutomationUnavailable', detail: 'store closed' },
      'sched-1',
      'inst-2',
    )
    expect(unavailable.ok).toBe(false)
    if (!unavailable.ok) expect(unavailable.error.status).toBe(503)

    const other = mapRelayScheduleDetailResult({ __typename: '%other' }, 'sched-1', 'inst-2')
    expect(other.ok).toBe(false)
    if (!other.ok) expect(other.error.code).toBe('invalid_schedule_union')
  })

  it('renders mapped Relay detail runs in ScheduleRunHistory without alert styling for cancelled/orphaned settlements and hides turn completion on quarantined reactions', () => {
    const req = gqlScheduleRequest({ scheduleId: 'sched-1', scheduleInstanceId: 'inst-2' })
    const detailData = gqlScheduledAutomationDetailData(req, [
      gqlScheduleWake({
        scheduleId: 'sched-1',
        scheduleInstanceId: 'inst-2',
        attemptId: 'cancelled',
        status: 'FAILED',
        settlementKind: 'CANCELLED_SCHEDULE',
        error: 'cancelled schedule settles its in-flight wake',
      }),
      gqlScheduleWake({
        scheduleId: 'sched-1',
        scheduleInstanceId: 'inst-2',
        attemptId: 'orphaned',
        status: 'FAILED',
        settlementKind: 'ORPHANED_ATTEMPT',
        error: 'schedule left running; wake disposed at store sweep',
      }),
      gqlScheduleWake({
        scheduleId: 'sched-1',
        scheduleInstanceId: 'inst-2',
        attemptId: 'interrupted',
        status: 'FAILED',
        settlementKind: 'PROCESS_INTERRUPTED',
        error: 'process interrupted',
      }),
      gqlScheduleWake({
        scheduleId: 'sched-1',
        scheduleInstanceId: 'inst-2',
        attemptId: 'quarantined',
        status: 'SUCCEEDED',
        settlementKind: 'ACCEPTED',
        keeperReactionEvidence: {
          status: 'QUARANTINED',
          turnStartedRecordedAtIso: '2026-12-08T00:00:02Z',
          turnFinishedRecordedAtIso: '2026-12-08T00:00:03Z',
          eventQueueAckRecordedAtIso: null,
          eventQueueCancelledRecordedAtIso: null,
          turnFinishedDisposition: 'COMPLETED',
          reason: 'reaction ledger row quarantined',
        },
      }),
    ]).scheduledAutomation as DetailUnion

    const detailRes = mapRelayScheduleDetailResult(detailData, 'sched-1', 'inst-2')
    expect(detailRes.ok).toBe(true)
    if (!detailRes.ok) return

    expect(detailRes.value.wakes.map((wake) => wake.settlement)).toEqual([
      'cancelled_schedule',
      'orphaned_attempt',
      'process_interrupted',
      'accepted',
    ])

    const { container, unmount } = render(
      html`<${ScheduleRunHistory} row=${detailRes.value.request} detail=${detailRes.value} />`,
    )
    try {
      const runs = Array.from(container.querySelectorAll('.wk-schedule-run'))
      expect(runs).toHaveLength(4)
      const [cancelled, orphaned, interrupted, quarantined] = runs

      expect(cancelled?.getAttribute('data-tone')).not.toBe('err')
      expect(cancelled?.querySelector('[role="alert"]')).toBeNull()
      expect(cancelled?.querySelector('.wk-notice--err')).toBeNull()
      expect(cancelled?.textContent).toContain('cancelled schedule settles its in-flight wake')

      expect(orphaned?.getAttribute('data-tone')).not.toBe('err')
      expect(orphaned?.querySelector('[role="alert"]')).toBeNull()
      expect(orphaned?.querySelector('.wk-notice--err')).toBeNull()
      expect(orphaned?.textContent).toContain('schedule left running; wake disposed at store sweep')

      expect(interrupted?.getAttribute('data-tone')).toBe('err')
      const alert = interrupted?.querySelector('[role="alert"]')
      expect(alert?.textContent).toBe('process interrupted')
      expect(alert?.classList.contains('wk-notice--err')).toBe(true)

      expect(quarantined?.querySelector('.wk-schedule-timeline')?.textContent).not.toContain('턴 완료')
      expect(quarantined?.textContent).toContain('reaction ledger row quarantined')

      // Failure-only filter retains only the interrupted run, excluding cancelled/orphaned/quarantined
      fireEvent.click(container.querySelector('button[aria-pressed="false"]')!)
      const filteredRuns = Array.from(container.querySelectorAll('.wk-schedule-run'))
      expect(filteredRuns).toHaveLength(1)
      expect(filteredRuns[0]?.querySelector('[role="alert"]')?.textContent).toBe('process interrupted')
    } finally {
      unmount()
    }
  })
})
