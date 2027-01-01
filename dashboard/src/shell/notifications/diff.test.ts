import { describe, expect, it } from 'vitest'
import type { ScheduleRow, ScheduleRun } from '../../workspaces/work/schedule-observation'
import type { BoardFeedPost, RuntimeAlertRow, TaskFeedItem } from './diff'
import { NotificationDiffer, askSeed } from './diff'
import { decodeRuntimeAlerts } from './feed'

const OBSERVED = Date.parse('2026-12-11T07:05:00Z')

function post(over: Partial<BoardFeedPost> = {}): BoardFeedPost {
  return {
    postId: 'p-1',
    title: '첫 글',
    author: 'sangsu',
    replyCount: 0,
    createdAtIso: '2026-12-11T06:00:00.000Z',
    postKind: 'HUMAN',
    ...over,
  }
}

function task(over: Partial<TaskFeedItem> = {}): TaskFeedItem {
  return {
    id: 'task-1',
    title: '알림 기능 구현',
    status: 'InProgress',
    verificationId: over.status === 'AwaitingVerification' ? 'vrf-pending' : null,
    assignee: 'sangsu',
    updatedAt: '2026-12-11T07:00:00.000Z',
    unansweredRejection: null,
    ...over,
  }
}

interface WakeInput {
  readonly attempt_id?: string
  readonly status?: ScheduleRun['status']
  readonly finished_at_iso?: string | null
  readonly error?: string | null
}

interface ReactionInput {
  readonly projection_status: 'matched_turn_finished'
  readonly turn_finished_recorded_at_iso: string
  readonly turn_finished_disposition: string
  readonly reason: string
}

interface RawScheduleInput {
  readonly schedule_id?: string
  readonly schedule_instance_id?: string | null
  readonly status?: ScheduleRow['status']
  readonly payload_keeper_name?: string | null
  readonly payload_summary?: string | null
  readonly last_wake?: WakeInput | null
  readonly keeper_reaction_evidence?: ReactionInput | null
}

function scheduleRow(over: RawScheduleInput = {}): RawScheduleInput {
  return {
    schedule_id: 'sched-1',
    status: 'scheduled',
    payload_keeper_name: 'sangsu',
    payload_summary: '매시 순찰',
    ...over,
  }
}

function wake(over: WakeInput = {}): WakeInput {
  return { attempt_id: 'att-1', status: 'succeeded', finished_at_iso: '2026-12-11T07:00:00.000Z', ...over }
}

function schedules(rows: readonly RawScheduleInput[]): readonly ScheduleRow[] {
  return rows.map((row) => ({
    scheduleId: row.schedule_id ?? 'sched-1',
    scheduleInstanceId: row.schedule_instance_id ?? null,
    status: row.status ?? 'scheduled',
    dueAt: null,
    nextDueAt: null,
    requestedAt: null,
    requestedBy: null,
    requestedByKind: null,
    createdAt: null,
    editedAt: null,
    expiresAt: null,
    expiresAtUnix: null,
    cancellation: null,
    recurrence: null,
    repeat: null,
    definition: null,
    keeperName: row.payload_keeper_name ?? null,
    target: null,
    summary: row.payload_summary ?? null,
    message: null,
    action: undefined,
    lastWake: row.last_wake ? {
      attemptId: row.last_wake.attempt_id ?? null,
      status: row.last_wake.status ?? null,
      settlement: null,
      dueAt: null,
      dispatchStartedAt: null,
      dispatchFinishedAt: row.last_wake.finished_at_iso ?? null,
      receipt: null,
      reaction: row.keeper_reaction_evidence ? {
        status: row.keeper_reaction_evidence.projection_status,
        turnStartedAt: null,
        turnFinishedAt: row.keeper_reaction_evidence.turn_finished_recorded_at_iso,
        ackAt: null,
        cancelledAt: null,
        outcome: row.keeper_reaction_evidence.turn_finished_disposition,
        reason: row.keeper_reaction_evidence.reason,
      } : null,
      error: row.last_wake.error ?? null,
    } : null,
    queueStatus: null,
    hold: null,
  }))
}

describe('NotificationDiffer · Board', () => {
  it.each(['😊', 'e\u0301', '\u1112\u1161\u11ab', '🇰🇷', '👩🏽‍💻'])(
    'does not leave part of %s at the end of a quoted title',
    cluster => {
      const differ = new NotificationDiffer()
      const prefix = '가'.repeat(78)
      const title = prefix + cluster + ' 뒤'
      differ.ingestBoard([post({ title })], OBSERVED)
      const reply = post({ title, replyCount: 1 })
      expect(differ.ingestBoard([reply], OBSERVED)).toMatchObject([{
        id: 'board:comment:p-1:1',
        body: { ko: `「${prefix}…」에 답글이 1건 달렸습니다.`, en: `1 reply to “${prefix}…”` },
        href: '/knowledge/board/p-1',
      }])
      expect(differ.ingestBoard([reply], OBSERVED)).toEqual([])
    },
  )

  it('keeps the entire last character if the new post fits, including at the ellipsis boundary', () => {
    const family = '👨‍👩‍👧'
    const full = '가'.repeat(140 - family.length) + family
    const beforeEllipsis = '가'.repeat(139 - family.length) + family
    for (const [title, body] of [[full, full], [beforeEllipsis + '추가', beforeEllipsis + '…']] as const) {
      const differ = new NotificationDiffer()
      differ.ingestBoard([], OBSERVED)
      expect(differ.ingestBoard([post({ title })], OBSERVED)).toMatchObject([{ body }])
    }
  })

  it('primes on the first read and reports nothing that was already there', () => {
    const differ = new NotificationDiffer()
    expect(differ.ingestBoard([post()], OBSERVED)).toEqual([])
    expect(differ.ingestBoard([post()], OBSERVED)).toEqual([])
  })

  it('reports a post younger than every post the baseline held, linking to the post', () => {
    const differ = new NotificationDiffer()
    differ.ingestBoard([post()], OBSERVED)
    const fresh = post({ postId: 'p-2', title: '둘째 글', author: 'code-reviewer', createdAtIso: '2026-12-11T07:01:00.000Z' })
    const seeds = differ.ingestBoard([fresh, post()], OBSERVED)
    expect(seeds).toHaveLength(1)
    expect(seeds[0]).toMatchObject({
      id: 'board:post:p-2',
      kind: 'board',
      title: { ko: '새 글 · code-reviewer', en: 'New post · code-reviewer' },
      body: '둘째 글',
      href: '/knowledge/board/p-2',
      at: Date.parse('2026-12-11T07:01:00.000Z'),
    })
    // The same snapshot again is not another event.
    expect(differ.ingestBoard([fresh, post()], OBSERVED)).toEqual([])
  })

  it('reports replies by comment count, once per count', () => {
    const differ = new NotificationDiffer()
    differ.ingestBoard([post()], OBSERVED)
    const replied = post({ replyCount: 2 })
    const seeds = differ.ingestBoard([replied], OBSERVED)
    expect(seeds).toHaveLength(1)
    expect(seeds[0]).toMatchObject({
      id: 'board:comment:p-1:2',
      kind: 'board',
      title: { ko: '새 답글 · sangsu의 글', en: 'New reply · Post by sangsu' },
      href: '/knowledge/board/p-1',
    })
    expect(seeds[0]?.body).toEqual({ ko: '「첫 글」에 답글이 2건 달렸습니다.', en: '2 replies to “첫 글”' })
    expect(differ.ingestBoard([replied], OBSERVED)).toEqual([])
  })

  it('reports no reply of a post whose replies it could not count before', () => {
    const differ = new NotificationDiffer()
    differ.ingestBoard([post()], OBSERVED, false)
    expect(differ.ingestBoard([post({ replyCount: 5 })], OBSERVED)).toEqual([])
    expect(differ.ingestBoard([post({ replyCount: 6 })], OBSERVED)).toMatchObject([{ id: 'board:comment:p-1:6' }])
  })

  it('does not call an older post that re-enters the window a new post', () => {
    const differ = new NotificationDiffer()
    differ.ingestBoard([post({ postId: 'p-9', createdAtIso: '2026-12-11T06:59:00.000Z' })], OBSERVED)
    const old = post({ postId: 'p-old', createdAtIso: '2026-12-10T01:00:00.000Z', replyCount: 4 })
    expect(differ.ingestBoard([post({ postId: 'p-9', createdAtIso: '2026-12-11T06:59:00.000Z' }), old], OBSERVED)).toEqual([])
  })

  it('keeps automation posts out of the feed of events', () => {
    const differ = new NotificationDiffer()
    differ.ingestBoard([post()], OBSERVED)
    const heartbeat = post({ postId: 'p-auto', postKind: 'AUTOMATION', createdAtIso: '2026-12-11T07:03:00.000Z' })
    expect(differ.ingestBoard([heartbeat, post()], OBSERVED)).toEqual([])
  })

  it('primes again after reset', () => {
    const differ = new NotificationDiffer()
    differ.ingestBoard([post()], OBSERVED)
    differ.reset()
    expect(differ.ingestBoard([post({ replyCount: 5 })], OBSERVED)).toEqual([])
  })
})

describe('NotificationDiffer · Tasks', () => {
  it('reads a verdict from the status change, both ways', () => {
    const differ = new NotificationDiffer()
    differ.ingestTasks([
      task({ id: 'task-a', status: 'AwaitingVerification' }),
      task({ id: 'task-b', status: 'AwaitingVerification', assignee: 'code-reviewer' }),
    ], OBSERVED)
    const seeds = differ.ingestTasks([
      task({ id: 'task-a', status: 'Done', updatedAt: '2026-12-11T07:02:00.000Z' }),
      task({ id: 'task-b', status: 'InProgress', assignee: 'code-reviewer', updatedAt: '2026-12-11T07:03:00.000Z' }),
    ], OBSERVED)
    expect(seeds.map((seed) => seed.id)).toEqual([
      'task:verdict:task-a:2026-12-11T07:02:00.000Z',
      'task:returned:["task-b","vrf-pending"]',
    ])
    expect(seeds[0]).toMatchObject({ kind: 'task', title: { ko: 'Task 승인 · sangsu', en: 'Task approved · sangsu' }, href: '/work/tasks/task-a' })
    expect(seeds[0]?.body).toBe('[task-a] 알림 기능 구현')
    expect(seeds[1]).toMatchObject({ kind: 'task', title: { ko: '검증 대기에서 돌아온 Task', en: 'Task back from review' } })
    expect(differ.ingestTasks([
      task({ id: 'task-a', status: 'Done', updatedAt: '2026-12-11T07:02:00.000Z' }),
      task({ id: 'task-b', status: 'InProgress', assignee: 'code-reviewer', updatedAt: '2026-12-11T07:03:00.000Z' }),
    ], OBSERVED)).toEqual([])
  })

  it('sees a verdict that came and went between two reads', () => {
    const differ = new NotificationDiffer()
    differ.ingestTasks([
      task({ id: 'task-fast', status: 'InProgress' }),
      task({ id: 'task-back', status: 'Claimed' }),
    ], OBSERVED)
    const seeds = differ.ingestTasks([
      task({ id: 'task-fast', status: 'Done' }),
      // Back in the producer's queue with the rejection nobody has answered.
      task({ id: 'task-back', status: 'Claimed', unansweredRejection: { verificationId: 'vrf-fast', committedAtMs: OBSERVED } }),
    ], OBSERVED)
    expect(seeds.map((seed) => seed.title)).toEqual([
      { ko: 'Task 승인 · sangsu', en: 'Task approved · sangsu' },
      { ko: 'Task 반려 · sangsu', en: 'Task rejected · sangsu' },
    ])
  })

  it('uses the submission even when a second rejection has the very same time and status', () => {
    const differ = new NotificationDiffer()
    const rejected = (verificationId: string) => task({
      unansweredRejection: { verificationId, committedAtMs: OBSERVED },
    })
    expect(differ.ingestTasks([rejected('first')], OBSERVED)).toEqual([])
    const second = differ.ingestTasks([rejected('second')], OBSERVED + 100)
    expect(second).toHaveLength(1)
    expect(second[0]).toMatchObject({ at: OBSERVED, href: '/work/tasks/task-1' })
    const changed = { ...rejected('second'), status: 'Claimed', updatedAt: '2026-12-11T08:00:00Z' } as const
    expect(differ.ingestTasks([changed], OBSERVED + 200)).toEqual([])
    const third = differ.ingestTasks([rejected('third')], OBSERVED + 300)
    expect(third).toHaveLength(1)
    expect(third[0]?.id).not.toBe(second[0]?.id)
    differ.reset()
    expect(differ.ingestTasks([rejected('third')], OBSERVED + 400)).toEqual([])
  })

  it('does not repeat an observed return when its rejection details appear later', () => {
    const differ = new NotificationDiffer()
    differ.ingestTasks([task({ status: 'AwaitingVerification', verificationId: 'vrf-a' })], OBSERVED)
    const returnedToWork = differ.ingestTasks([task({ assignee: 'next-owner' })], OBSERVED)
    expect(returnedToWork).toHaveLength(1)
    expect(returnedToWork[0]?.title).toEqual({ ko: '검증 대기에서 돌아온 Task', en: 'Task back from review' })
    const returned = task({ unansweredRejection: { verificationId: 'vrf-a', committedAtMs: OBSERVED } })
    expect(differ.ingestTasks([returned], OBSERVED)).toEqual([])
    const later = task({ unansweredRejection: { verificationId: 'vrf-b', committedAtMs: OBSERVED } })
    expect(differ.ingestTasks([later], OBSERVED)).toHaveLength(1)
  })

  it('reports no verdict where the feeds show none', () => {
    const differ = new NotificationDiffer()
    differ.ingestTasks([
      task({ id: 'task-todo', status: 'Todo', assignee: null }),
      task({ id: 'task-wait', status: 'AwaitingVerification' }),
      task({ id: 'task-claim', status: 'Todo' }),
    ], OBSERVED)
    const seeds = differ.ingestTasks([
      // Created and finished between two reads: no work was ever seen on it.
      task({ id: 'task-todo', status: 'Done', assignee: null }),
      // A cancelled submission is not a verdict.
      task({ id: 'task-wait', status: 'Cancelled' }),
      task({ id: 'task-claim', status: 'Claimed' }),
    ], OBSERVED)
    expect(seeds).toEqual([])
  })

  it('ignores a task that was not in the baseline', () => {
    const differ = new NotificationDiffer()
    differ.ingestTasks([], OBSERVED)
    expect(differ.ingestTasks([task({ status: 'Done' })], OBSERVED)).toEqual([])
  })
})

describe('NotificationDiffer · asks', () => {
  const open = (askId: string) => ({ askId, keeper: 'sangsu', promptSummary: '이거 맞나요?' })

  it('observes one Keeper leaving even while a namesake waits for the other', () => {
    const first = open('shared')
    const second = { ...first, keeper: 'beta' }
    const differ = new NotificationDiffer()
    expect(differ.ingestOpenAsks([first, second])).toEqual([])
    expect(differ.ingestOpenAsks([second])).toEqual([first])
    expect(differ.ingestOpenAsks([])).toEqual([second])
    expect(askSeed(first, null, 1).id).not.toBe(askSeed(second, null, 1).id)
  })

  it('returns the asks that left the open set, and only those', () => {
    const differ = new NotificationDiffer()
    expect(differ.ingestOpenAsks([open('ask-1'), open('ask-2')])).toEqual([])
    expect(differ.ingestOpenAsks([open('ask-1'), open('ask-3')])).toEqual([open('ask-2')])
    expect(differ.ingestOpenAsks([open('ask-1'), open('ask-3')])).toEqual([])
  })
})

describe('askSeed', () => {
  const row = { askId: 'ask-9', keeper: 'sangsu', promptSummary: '릴리스 해도 됩니까' }

  it('names an answer and opens the ask in the Inbox', () => {
    const seed = askSeed(row, { state: 'answered', at: Date.parse('2026-12-11T07:00:00Z') }, OBSERVED)
    expect(seed).toMatchObject({
      id: 'ask:answered:["keeper_ask","sangsu","ask-9"]',
      kind: 'ask',
      title: { ko: 'Ask 답변 도착 · sangsu', en: 'Question answered · sangsu' },
      href: '/work/inbox',
      at: Date.parse('2026-12-11T07:00:00Z'),
    })
    expect(seed.body).toEqual({
      ko: '릴리스 해도 됩니까 — 답변이 기록됐습니다.',
      en: '릴리스 해도 됩니까 — An answer was recorded.',
    })
  })

  it('names a withdrawal', () => {
    const seed = askSeed(row, { state: 'withdrawn', at: null, reason: '전제가 사라졌다' }, OBSERVED)
    expect(seed).toMatchObject({
      id: 'ask:withdrawn:["keeper_ask","sangsu","ask-9"]',
      title: { ko: 'Ask 철회 · sangsu', en: 'Question withdrawn · sangsu' },
      at: OBSERVED,
    })
    const original = '릴리스 해도 됩니까 — 전제가 사라졌다'
    expect(seed.body).toEqual({ ko: original, en: original })
  })

  it('says only that the ask left when the resolution could not be read', () => {
    const seed = askSeed(row, null, OBSERVED)
    expect(seed).toMatchObject({
      id: 'ask:settled:["keeper_ask","sangsu","ask-9"]',
      title: { ko: '질문 대기 종료 · sangsu', en: 'Question no longer pending · sangsu' },
      href: '/work/inbox',
    })
    expect(seed.body).toEqual({
      ko: expect.stringContaining('대기 목록에서 빠졌습니다'),
      en: expect.stringContaining('Check Inbox for details'),
    })
    const missing = askSeed({ ...row, promptSummary: null }, null, OBSERVED)
    expect(missing.body).toEqual({
      ko: expect.stringContaining('(질문 없음)'),
      en: expect.stringContaining('(No question)'),
    })
  })
})

describe('NotificationDiffer · schedules', () => {
  it('primes historical attempts on the first partial sighting and remembers them across page gaps', () => {
    const differ = new NotificationDiffer()
    const seen = schedules([
      scheduleRow({ last_wake: wake() }),
      scheduleRow({ schedule_id: 'sched-2', last_wake: wake({ status: 'failed' }) }),
    ])
    expect(differ.ingestSchedules(seen, OBSERVED, false)).toEqual([])
    expect(differ.ingestSchedules([], OBSERVED, false)).toEqual([])
    expect(differ.ingestSchedules(seen, OBSERVED)).toEqual([])
    expect(differ.ingestSchedules(seen, OBSERVED)).toEqual([])
  })

  it('forgets a replaced instance on a partial page without ending it or replaying the new history', () => {
    const differ = new NotificationDiffer()
    differ.ingestSchedules(schedules([scheduleRow({ schedule_instance_id: 'old' })]), OBSERVED)
    const edited = schedules([scheduleRow({ schedule_instance_id: 'new', last_wake: wake() })])
    expect(differ.ingestSchedules(edited, OBSERVED, false)).toEqual([])
    expect(differ.ingestSchedules(edited, OBSERVED, false)).toEqual([])
    expect(differ.ingestSchedules([], OBSERVED, false)).toEqual([])
    expect(differ.ingestSchedules([], OBSERVED).map(seed => seed.id)).toEqual(['schedule:end:sched-1:new'])
  })

  it('reports a delivered run once per attempt', () => {
    const differ = new NotificationDiffer()
    differ.ingestSchedules(schedules([scheduleRow()]), OBSERVED)
    const ran = scheduleRow({ last_wake: wake() })
    const seeds = differ.ingestSchedules(schedules([ran]), OBSERVED)
    expect(seeds).toHaveLength(1)
    expect(seeds[0]).toMatchObject({
      id: 'schedule:run:sched-1:att-1:delivered',
      kind: 'schedule',
      title: { ko: '예약 실행 · sangsu', en: 'Scheduled run · sangsu' },
      href: '/work/schedules?keeper=sangsu&history=1',
      at: Date.parse('2026-12-11T07:00:00.000Z'),
    })
    expect(seeds[0]?.body).toEqual({
      ko: '매시 순찰 — 전달 성공 · 턴 확인 전',
      en: '매시 순찰 — Delivered · turn unconfirmed',
    })
    expect(differ.ingestSchedules(schedules([ran]), OBSERVED)).toEqual([])
    // The next attempt is its own event.
    const next = differ.ingestSchedules(schedules([scheduleRow({ last_wake: wake({ attempt_id: 'att-2' }) })]), OBSERVED)
    expect(next.map((seed) => seed.id)).toEqual(['schedule:run:sched-1:att-2:delivered'])
  })

  it('does not report an attempt still in flight, then reports it when it settles', () => {
    const differ = new NotificationDiffer()
    differ.ingestSchedules(schedules([scheduleRow({ last_wake: wake() })]), OBSERVED)
    const flying = scheduleRow({ status: 'running', last_wake: wake({ attempt_id: 'att-2', status: 'running', finished_at_iso: null }) })
    expect(differ.ingestSchedules(schedules([flying]), OBSERVED)).toEqual([])
    const landed = scheduleRow({ last_wake: wake({ attempt_id: 'att-2' }) })
    expect(differ.ingestSchedules(schedules([landed]), OBSERVED).map((seed) => seed.id))
      .toEqual(['schedule:run:sched-1:att-2:delivered'])
  })

  it('reports a failed dispatch, and a keeper turn that failed after delivery', () => {
    const differ = new NotificationDiffer()
    differ.ingestSchedules(schedules([scheduleRow({ last_wake: wake() })]), OBSERVED)
    const failedDispatch = scheduleRow({
      last_wake: wake({ attempt_id: 'att-2', status: 'failed', error: 'runner refused' }),
    })
    const first = differ.ingestSchedules(schedules([failedDispatch]), OBSERVED)
    expect(first.map((seed) => seed.id)).toEqual(['schedule:run:sched-1:att-2:failed'])
    expect(first[0]?.title).toEqual({ ko: '예약 실행 실패 · sangsu', en: 'Scheduled run failed · sangsu' })
    expect(first[0]?.body).toEqual({
      ko: '매시 순찰 — 전달 실패: runner refused',
      en: '매시 순찰 — Delivery failed: runner refused',
    })

    // A delivered attempt whose turn is observed failing afterwards is reported
    // once for the delivery and once for the failure.
    differ.reset()
    differ.ingestSchedules(schedules([scheduleRow()]), OBSERVED)
    const delivered = scheduleRow({ last_wake: wake({ attempt_id: 'att-3' }) })
    expect(differ.ingestSchedules(schedules([delivered]), OBSERVED)).toHaveLength(1)
    const turnFailed = scheduleRow({
      ...delivered,
      keeper_reaction_evidence: {
        projection_status: 'matched_turn_finished',
        turn_finished_recorded_at_iso: '2026-12-11T07:04:00.000Z',
        turn_finished_disposition: 'failed',
        reason: 'lane error',
      },
    })
    const second = differ.ingestSchedules(schedules([turnFailed]), OBSERVED)
    expect(second.map((seed) => seed.id)).toEqual(['schedule:run:sched-1:att-3:failed'])
    expect(second[0]?.body).toEqual({
      ko: expect.stringContaining('Keeper 턴 실패'),
      en: expect.stringContaining('Keeper turn failed'),
    })
    expect(differ.ingestSchedules(schedules([turnFailed]), OBSERVED)).toEqual([])
  })

  it('reports a schedule that left the active page, but not one replaced in place', () => {
    const differ = new NotificationDiffer()
    const first = scheduleRow({ schedule_instance_id: 'inst-1' })
    const other = scheduleRow({ schedule_id: 'sched-2', payload_keeper_name: null, payload_summary: null })
    differ.ingestSchedules(schedules([first, other]), OBSERVED)

    // Replaced: the same schedule id is present under a new instance.
    const replaced = scheduleRow({ schedule_instance_id: 'inst-2' })
    expect(differ.ingestSchedules(schedules([replaced, other]), OBSERVED)).toEqual([])

    // Ended: absent, with no successor under its id.
    const seeds = differ.ingestSchedules(schedules([other]), OBSERVED)
    expect(seeds.map((seed) => seed.id)).toEqual(['schedule:end:sched-1:inst-2'])
    expect(seeds[0]).toMatchObject({
      kind: 'schedule',
      title: { ko: '예약 종료 · sangsu', en: 'Schedule ended · sangsu' },
      href: '/work/schedules/sched-1?keeper=sangsu&history=1&instance=inst-2',
    })
    expect(seeds[0]?.body).toEqual({
      ko: expect.stringContaining('활성 예약에서 빠졌습니다'),
      en: expect.stringContaining('No longer active'),
    })
  })

  it('says Lane for a row with no keeper', () => {
    const differ = new NotificationDiffer()
    const lane = scheduleRow({ payload_keeper_name: null, payload_summary: 'lane 점검' })
    differ.ingestSchedules(schedules([lane]), OBSERVED)
    const seeds = differ.ingestSchedules(schedules([{ ...lane, last_wake: wake() }]), OBSERVED)
    expect(seeds[0]?.title).toEqual({ ko: '예약 실행 · Lane', en: 'Scheduled run · Lane' })
  })
})

describe('NotificationDiffer · runtime alerts', () => {
  const account: RuntimeAlertRow = {
    kind: 'account_needs_person',
    scopeId: 'scope-a',
    accounts: ['Own A'],
    runtimeIds: ['own_a.model', 'own_a.small'],
    cause: 'credential_rejected',
  }
  const assignment: RuntimeAlertRow = {
    kind: 'no_callable_candidate',
    assignmentId: 'lane-a',
    releaseAt: Date.parse('2026-12-20T15:00:00Z'),
    releaseModel: 'model (Own A)',
    keepers: ['alpha', 'beta'],
  }
  const read = (differ: NotificationDiffer, instanceId: string, alerts: readonly RuntimeAlertRow[], at = OBSERVED) =>
    differ.ingestRuntimeAlerts({ instanceId, alerts }, at)

  it('tells what holds on the first read from a server once, together, and stays quiet on the same list', () => {
    const differ = new NotificationDiffer()
    const seeds = read(differ, 'inst-1', [account, assignment])
    expect(seeds).toHaveLength(1)
    expect(seeds[0]).toMatchObject({
      id: 'runtime:open:inst-1:account:scope-a\u0000assignment:lane-a',
      kind: 'runtime',
      title: { ko: '모델 알림 2건', en: '2 model alerts' },
      body: {
        ko: expect.stringContaining('계정 확인 필요 · Own A'),
        en: expect.stringContaining('Check your account · Own A'),
      },
    })
    expect(read(differ, 'inst-1', [account, assignment])).toEqual([])
  })

  it('gives the billing reason on the opening list and when the alert returns', () => {
    const differ = new NotificationDiffer()
    const billing: RuntimeAlertRow = { ...account, cause: 'payment_refused' }
    const opening = read(differ, 'inst-1', [billing])
    expect(read(differ, 'inst-1', [billing], OBSERVED + 1)).toEqual([])
    expect(read(differ, 'inst-1', [], OBSERVED + 2)).toHaveLength(1)
    const again = read(differ, 'inst-1', [billing], OBSERVED + 3)
    expect(again[0]?.id).not.toBe(opening[0]?.id)
    for (const notice of [opening, again]) {
      expect(notice).toHaveLength(1)
      expect(notice[0]?.body).toEqual({
        ko: expect.stringContaining('구독이나 결제 문제로 거절됐습니다'),
        en: expect.stringContaining('refused the request because of a billing or subscription problem'),
      })
    }
  })

  it('primes silently on an empty first list', () => {
    const differ = new NotificationDiffer()
    expect(read(differ, 'inst-1', [])).toEqual([])
    expect(read(differ, 'inst-1', [account]).map((seed) => seed.title)).toEqual([
      { ko: '계정 확인 필요 · Own A', en: 'Check your account · Own A' },
    ])
  })

  it('tells an alert when it appears and when it goes, by its subject', () => {
    const differ = new NotificationDiffer()
    read(differ, 'inst-1', [account])
    const raised = read(differ, 'inst-1', [account, assignment], OBSERVED + 1)
    expect(raised.map((seed) => [seed.id, seed.href])).toEqual([
      [`runtime:raised:inst-1:assignment:lane-a:${OBSERVED + 1}`, '/models'],
    ])
    expect(raised[0]?.body).toEqual({
      ko: expect.stringContaining('alpha, beta'),
      en: expect.stringContaining('alpha, beta'),
    })
    const moved: RuntimeAlertRow = { ...assignment, releaseAt: assignment.releaseAt + 60_000, keepers: ['alpha'] }
    const otherCause: RuntimeAlertRow = { ...account, cause: 'every_request_refused' }
    expect(read(differ, 'inst-1', [otherCause, moved], OBSERVED + 2)).toEqual([])
    expect(read(differ, 'inst-1', [moved], OBSERVED + 3).map((seed) => [seed.id, seed.title, seed.href])).toEqual([
      [`runtime:cleared:inst-1:account:scope-a:${OBSERVED + 3}`,
        { ko: '계정 알림 풀림 · Own A', en: 'Account alert cleared · Own A' }, '/models'],
    ])
  })

  it('reads a list from a new server or workspace as a new list', () => {
    const differ = new NotificationDiffer()
    read(differ, 'inst-1', [account])
    const seeds = read(differ, 'inst-2', [account])
    expect(seeds.map((seed) => seed.id)).toEqual(['runtime:open:inst-2:account:scope-a'])
  })

  it('names the same list with the same id after a reset', () => {
    const differ = new NotificationDiffer()
    const before = read(differ, 'inst-1', [account])
    differ.reset()
    expect(read(differ, 'inst-1', [account], OBSERVED + 5).map((seed) => seed.id)).toEqual(before.map((seed) => seed.id))
  })

  it('tells a server outside the Mac login once, whichever accounts it cannot read', () => {
    const differ = new NotificationDiffer()
    read(differ, 'inst-1', [])
    const { alerts } = decodeRuntimeAlerts({
      instance_id: 'inst-1',
      alerts: [{ kind: 'outside_mac_login', accounts: ['Claude A'], runtime_ids: ['claude_a.model'] }],
    })
    const raised = read(differ, 'inst-1', alerts, OBSERVED + 1)
    expect(raised.map((seed) => [seed.id, seed.href])).toEqual([
      [`runtime:raised:inst-1:mac_login:${OBSERVED + 1}`, '/models'],
    ])
    expect(raised[0]?.body).toEqual({
      ko: expect.stringContaining('Claude A'),
      en: expect.stringContaining('Claude A'),
    })
    const more: RuntimeAlertRow = { kind: 'outside_mac_login', accounts: ['Claude A', 'Claude B'], runtimeIds: ['claude_a.model', 'claude_b.model'] }
    expect(read(differ, 'inst-1', [more], OBSERVED + 2)).toEqual([])
  })

  it('does not call an account cleared when the Mac login alert takes its place', () => {
    const differ = new NotificationDiffer()
    const other: RuntimeAlertRow = { ...account, scopeId: 'scope-b', accounts: ['Own B'], runtimeIds: ['own_b.model'] }
    read(differ, 'inst-1', [account, other])
    const outside: RuntimeAlertRow = { kind: 'outside_mac_login', accounts: ['Own A'], runtimeIds: ['own_a.model', 'own_a.small'] }
    expect(read(differ, 'inst-1', [outside], OBSERVED + 1).map((seed) => seed.id)).toEqual([
      `runtime:raised:inst-1:mac_login:${OBSERVED + 1}`,
      `runtime:cleared:inst-1:account:scope-b:${OBSERVED + 1}`,
    ])
  })

  it('tracks verifier_lane_blocked alerts with and without a stated release', () => {
    const differ = new NotificationDiffer()
    const blocked: RuntimeAlertRow = {
      kind: 'verifier_lane_blocked',
      laneId: 'verifier_exact',
      models: ['a (Claude)', 'b (OpenAI)'],
      releaseAt: null,
      releaseModel: null,
    }
    read(differ, 'inst-1', [])
    const raised = read(differ, 'inst-1', [blocked], OBSERVED + 1)
    expect(raised).toHaveLength(1)
    expect(raised[0]).toMatchObject({
      id: `runtime:raised:inst-1:verifier_lane:verifier_exact:${OBSERVED + 1}`,
      title: { ko: '내부 작업 막힘 · 작업 검증', en: 'Internal job blocked · Work verification' },
      href: '/models',
    })
    expect(raised[0]?.body).toEqual({
      ko: expect.stringContaining('a (Claude), b (OpenAI)'),
      en: expect.stringContaining('a (Claude), b (OpenAI)'),
    })
    expect(raised[0]?.body).toEqual({
      ko: expect.stringContaining('계정의 로그인과 한도, 모델의 도구 지원 설정, 공식 클라이언트의 업데이트를 확인하세요'),
      en: expect.stringContaining('No return time is known'),
    })
    const withRelease: RuntimeAlertRow = {
      ...blocked,
      releaseAt: Date.parse('2026-12-22T09:00:00Z'),
      releaseModel: 'a (Claude)',
    }
    expect(read(differ, 'inst-1', [withRelease], OBSERVED + 2)).toEqual([])
    const openWithRelease = read(differ, 'inst-2', [withRelease], OBSERVED + 3)
    expect(openWithRelease[0]?.body).toEqual({
      ko: expect.stringContaining('먼저 풀리는 모델: a (Claude)'),
      en: expect.stringContaining('a (Claude) is due back first'),
    })
    const cleared = read(differ, 'inst-2', [], OBSERVED + 4)
    expect(cleared.map((seed) => seed.title)).toEqual([
      { ko: '내부 작업 알림 풀림 · 작업 검증', en: 'Internal job alert cleared · Work verification' },
    ])
  })

  it('reads a list that says no account can check finished work', () => {
    const differ = new NotificationDiffer()
    read(differ, 'inst-1', [])
    const { alerts } = decodeRuntimeAlerts({
      instance_id: 'inst-1',
      alerts: [{
        kind: 'verifier_lane_blocked', lane_id: 'verifier_exact', slot_ids: [], models: [],
        release_at: null, release_runtime_id: null, release_model: null,
      }],
    })
    expect(read(differ, 'inst-1', alerts, OBSERVED + 1).map((seed) => seed.id)).toEqual([
      `runtime:raised:inst-1:verifier_lane:verifier_exact:${OBSERVED + 1}`,
    ])
  })
})
