// @vitest-environment happy-dom
import { act, cleanup, render } from '@testing-library/react'
import { h } from '../../lib/html'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { orderByLongestInState, orderTasksForChip, TaskRejectionBadge, TaskStateAge, taskStateAgeText, taskStateSinceMs } from './task-state-age'
import { computeTaskFilterCounts, decodeTaskItem, decodeUnansweredRejection, filterTasksByChip } from './types'
import type { TaskFilterChip, TaskItem, TaskStatus } from './types'

const NOW_MS = Date.parse('2026-12-04T12:00:00Z')
const MINUTE_MS = 60_000
const HOUR_MS = 60 * MINUTE_MS

const isoBefore = (ms: number): string => new Date(NOW_MS - ms).toISOString()

const task = (id: string, status: TaskStatus, updatedAt: string | null): TaskItem => ({
  id,
  title: id,
  description: null,
  priority: 3,
  status,
  assignee: null,
  goalId: null,
  verificationId: null,
  createdAt: null,
  updatedAt,
  cancelledBy: null,
  cancelReason: null,
  unansweredRejection: null,
  flawRejections: { kind: 'read', rows: [] },
  handoff: { kind: 'absent' },
})

const rejected = (id: string, startedAt: string, committedAt: string, delivery: 'awaiting_delivery' | 'delivered' = 'delivered'): TaskItem => ({
  ...task(id, 'InProgress', startedAt),
  unansweredRejection: { kind: 'read', committedAtMs: Date.parse(committedAt), delivery },
})

/** A Task whose row carries a rejection that did not read. */
const rejectedUntimed = (id: string, startedAt: string): TaskItem => ({
  ...task(id, 'InProgress', startedAt),
  unansweredRejection: { kind: 'unreadable' },
})

const ids = (tasks: readonly TaskItem[]): string[] => tasks.map((each) => each.id)

describe('workspaces/work task state age', () => {
  it('reads the instant the current status carries', () => {
    expect(taskStateSinceMs({ updatedAt: '2026-12-04T11:00:00Z', unansweredRejection: null })).toBe(NOW_MS - HOUR_MS)
  })

  it('has no instant for a missing time, a calendar day, a bare number, or text that is no time', () => {
    expect(taskStateSinceMs({ updatedAt: null, unansweredRejection: null })).toBeNull()
    expect(taskStateSinceMs({ updatedAt: '2026-12-04', unansweredRejection: null })).toBeNull()
    expect(taskStateSinceMs({ updatedAt: '0', unansweredRejection: null })).toBeNull()
    expect(taskStateSinceMs({ updatedAt: 'not a time', unansweredRejection: null })).toBeNull()
  })

  it('puts the Task longest in its state first and keeps untimed Tasks after, in place', () => {
    const tasks = [
      task('untimed-a', 'InProgress', null),
      task('five-minutes', 'InProgress', isoBefore(5 * MINUTE_MS)),
      task('two-hours', 'Claimed', isoBefore(2 * HOUR_MS)),
      task('untimed-b', 'Claimed', 'not a time'),
      task('one-hour', 'InProgress', isoBefore(HOUR_MS)),
    ]
    expect(ids(orderByLongestInState(tasks))).toEqual(['two-hours', 'one-hour', 'five-minutes', 'untimed-a', 'untimed-b'])
  })

  it('keeps the order of two Tasks that changed at the same moment', () => {
    const at = isoBefore(HOUR_MS)
    const tasks = [task('first', 'InProgress', at), task('second', 'InProgress', at)]
    expect(ids(orderByLongestInState(tasks))).toEqual(['first', 'second'])
  })

  it('orders only the filters that list work in flight', () => {
    const tasks = [
      task('new', 'AwaitingVerification', isoBefore(MINUTE_MS)),
      task('old', 'AwaitingVerification', isoBefore(HOUR_MS)),
    ]
    const ordered: readonly TaskFilterChip[] = ['active', 'rejected', 'awaiting_verify']
    const untouched: readonly TaskFilterChip[] = ['all', 'todo', 'unlinked', 'done', 'cancelled']
    for (const chip of ordered) expect(ids(orderTasksForChip(tasks, chip))).toEqual(['old', 'new'])
    for (const chip of untouched) expect(orderTasksForChip(tasks, chip)).toBe(tasks)
  })

  it('says what the time means for each status', () => {
    const since = isoBefore(47 * MINUTE_MS)
    const text = (status: TaskStatus): string | null => taskStateAgeText({ status, updatedAt: since, unansweredRejection: null }, NOW_MS)
    expect(text('Todo')).toBe('만든 지 47분')
    expect(text('Claimed')).toBe('맡은 지 47분')
    expect(text('InProgress')).toBe('시작한 지 47분')
    expect(text('AwaitingVerification')).toBe('47분째 검증 대기')
    expect(text('Done')).toBe('47분 전 완료')
    expect(text('Cancelled')).toBe('47분 전 취소')
  })

  it('counts a Task whose rejection is unanswered from the rejection, not from its first start', () => {
    const sentBack = rejected('sent-back', isoBefore(30 * HOUR_MS), isoBefore(2 * HOUR_MS))
    expect(taskStateSinceMs(sentBack)).toBe(NOW_MS - 2 * HOUR_MS)
    expect(taskStateAgeText(sentBack, NOW_MS)).toBe('반려된 지 2시간 · 재제출 없음')
    const waiting = rejected('waiting', isoBefore(30 * HOUR_MS), isoBefore(5 * MINUTE_MS), 'awaiting_delivery')
    expect(taskStateAgeText(waiting, NOW_MS)).toBe('반려된 지 5분 · 아직 전달 안 됨')
  })

  it('has no instant for a rejection that did not read, even when the status carries one', () => {
    const untimed = rejectedUntimed('untimed', isoBefore(HOUR_MS))
    expect(taskStateSinceMs(untimed)).toBeNull()
    expect(taskStateAgeText(untimed, NOW_MS)).toBeNull()
  })

  it('lists and counts the Tasks whose rejection is unanswered under their own filter, longest first', () => {
    const tasks = [
      task('plain', 'InProgress', isoBefore(HOUR_MS)),
      rejected('rejected-an-hour', isoBefore(50 * HOUR_MS), isoBefore(HOUR_MS)),
      rejectedUntimed('untimed', isoBefore(2 * HOUR_MS)),
      rejected('rejected-a-day', isoBefore(40 * HOUR_MS), isoBefore(24 * HOUR_MS)),
    ]
    const listed = filterTasksByChip(tasks, 'rejected')
    expect(ids(listed)).toEqual(['rejected-an-hour', 'untimed', 'rejected-a-day'])
    expect(ids(orderTasksForChip(listed, 'rejected'))).toEqual(['rejected-a-day', 'rejected-an-hour', 'untimed'])
    const counts = computeTaskFilterCounts(tasks)
    expect(counts.rejected).toBe(3)
    expect(counts.active).toBe(4)
  })

  it('orders a rejected Task among those in flight by when it was rejected', () => {
    const tasks = [
      task('started-three-hours', 'InProgress', isoBefore(3 * HOUR_MS)),
      rejected('rejected-a-day', isoBefore(40 * HOUR_MS), isoBefore(24 * HOUR_MS)),
      rejected('rejected-an-hour', isoBefore(50 * HOUR_MS), isoBefore(HOUR_MS)),
    ]
    expect(ids(orderByLongestInState(tasks))).toEqual(['rejected-a-day', 'started-three-hours', 'rejected-an-hour'])
  })

  it('says nothing for a Task with no time', () => {
    expect(taskStateAgeText({ status: 'InProgress', updatedAt: null, unansweredRejection: null }, NOW_MS)).toBeNull()
  })

  it('reads a time ahead of this clock as no wait, not a negative one', () => {
    const ahead = new Date(NOW_MS + MINUTE_MS).toISOString()
    expect(taskStateAgeText({ status: 'AwaitingVerification', updatedAt: ahead, unansweredRejection: null }, NOW_MS)).toBe('0초째 검증 대기')
  })
})

describe('a Task row\'s unanswered rejection', () => {
  const wire = {
    verification_id: 'vrf-1',
    authority: { kind: 'system_llm_agent', actor: 'run-1' },
    committed_at: '2026-12-04T10:00:00Z',
    delivery: 'delivered',
  }
  const row = (unanswered_rejection: unknown): unknown => ({
    id: 'task-1',
    title: 'Task',
    status: 'in_progress',
    updated_at: '2026-12-03T10:00:00Z',
    unanswered_rejection,
  })

  const COMMITTED_MS = Date.parse(wire.committed_at)

  it('reads the rejection the server writes on the row', () => {
    expect(decodeTaskItem(row(wire))?.unansweredRejection)
      .toEqual({ kind: 'read', committedAtMs: COMMITTED_MS, delivery: 'delivered' })
    expect(decodeUnansweredRejection({ ...wire, delivery: 'awaiting_delivery' }))
      .toEqual({ kind: 'read', committedAtMs: COMMITTED_MS, delivery: 'awaiting_delivery' })
  })

  it('reads only the time and the delivery, so an authority this screen does not know still reads', () => {
    expect(decodeUnansweredRejection({ committed_at: wire.committed_at, delivery: 'delivered', authority: { kind: 'another_authority' } }))
      .toEqual({ kind: 'read', committedAtMs: COMMITTED_MS, delivery: 'delivered' })
  })

  it('reads a Task with none, and a row that carries no such field, as no rejection', () => {
    expect(decodeTaskItem(row(null))?.unansweredRejection).toBeNull()
    expect(decodeTaskItem({ id: 'task-1', title: 'Task', status: 'in_progress' })?.unansweredRejection).toBeNull()
  })

  it('keeps a rejection whose time or delivery does not read as a rejection, and does not time it', () => {
    const shapes: readonly unknown[] = [
      'delivered',
      true,
      [],
      {},
      { ...wire, delivery: 'read' },
      { ...wire, delivery: undefined },
      { ...wire, committed_at: '' },
      { ...wire, committed_at: 'not a time' },
      { ...wire, committed_at: 1795253000 },
    ]
    for (const shape of shapes) expect(decodeUnansweredRejection(shape)).toEqual({ kind: 'unreadable' })
    expect(decodeTaskItem(row({ ...wire, delivery: 'read' }))?.unansweredRejection).toEqual({ kind: 'unreadable' })
  })
})

describe('TaskStateAge', () => {
  const age = (host: Element): HTMLElement | null => host.querySelector('[data-testid="task-row-state-age"]')

  beforeEach(() => {
    vi.useFakeTimers()
    // The shared clock reads fractional seconds; the row must not print them.
    vi.setSystemTime(NOW_MS + 470)
  })

  afterEach(() => {
    cleanup()
    vi.useRealTimers()
  })

  it('shows the duration, says what it counts in the tooltip, and keeps both current', () => {
    const view = render(h(TaskStateAge, { task: { status: 'AwaitingVerification', updatedAt: isoBefore(47 * MINUTE_MS), unansweredRejection: null } }))
    expect(age(view.container)?.textContent).toBe('47분')
    expect(age(view.container)?.title).toBe('47분째 검증 대기')

    act(() => {
      vi.advanceTimersByTime(20 * MINUTE_MS)
    })
    expect(age(view.container)?.textContent).toBe('1시간')
    expect(age(view.container)?.title).toBe('1시간째 검증 대기')
  })

  it('marks a Task whose rejection is unanswered, and only that Task', () => {
    const badge = (host: Element): HTMLElement | null => host.querySelector('[data-testid="task-row-rejected"]')
    const marked = render(h(TaskRejectionBadge, { task: rejected('sent-back', isoBefore(3 * HOUR_MS), isoBefore(HOUR_MS)) }))
    expect(badge(marked.container)?.textContent).toBe('반려됨')
    expect(badge(marked.container)?.getAttribute('title')).toBeNull()
    const untimed = render(h(TaskRejectionBadge, { task: rejectedUntimed('untimed', isoBefore(HOUR_MS)) }))
    expect(badge(untimed.container)?.textContent).toBe('반려됨')
    expect(badge(untimed.container)?.getAttribute('title')).toBe('반려된 시각이나 전달 여부를 읽지 못했습니다')
    const plain = render(h(TaskRejectionBadge, { task: task('plain', 'InProgress', isoBefore(HOUR_MS)) }))
    expect(badge(plain.container)).toBeNull()
  })

  it('draws nothing for a Task with no time', () => {
    const view = render(h(TaskStateAge, { task: { status: 'InProgress', updatedAt: null, unansweredRejection: null } }))
    expect(age(view.container)).toBeNull()
  })
})
