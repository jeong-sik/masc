// @vitest-environment happy-dom
import { act, cleanup, render } from '@testing-library/preact'
import { h } from 'preact'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { orderByLongestInState, orderTasksForChip, TaskStateAge, taskStateAgeText, taskStateSinceMs } from './task-state-age'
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
  handoff: { kind: 'absent' },
})

const ids = (tasks: readonly TaskItem[]): string[] => tasks.map((each) => each.id)

describe('workspaces/work task state age', () => {
  it('reads the instant the current status carries', () => {
    expect(taskStateSinceMs({ updatedAt: '2026-12-04T11:00:00Z' })).toBe(NOW_MS - HOUR_MS)
  })

  it('has no instant for a missing time, a calendar day, a bare number, or text that is no time', () => {
    expect(taskStateSinceMs({ updatedAt: null })).toBeNull()
    expect(taskStateSinceMs({ updatedAt: '2026-12-04' })).toBeNull()
    expect(taskStateSinceMs({ updatedAt: '0' })).toBeNull()
    expect(taskStateSinceMs({ updatedAt: 'not a time' })).toBeNull()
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
    const ordered: readonly TaskFilterChip[] = ['active', 'awaiting_verify']
    const untouched: readonly TaskFilterChip[] = ['all', 'todo', 'unlinked', 'done', 'cancelled', 'schedules']
    for (const chip of ordered) expect(ids(orderTasksForChip(tasks, chip))).toEqual(['old', 'new'])
    for (const chip of untouched) expect(orderTasksForChip(tasks, chip)).toBe(tasks)
  })

  it('says what the time means for each status', () => {
    const since = isoBefore(47 * MINUTE_MS)
    const text = (status: TaskStatus): string | null => taskStateAgeText({ status, updatedAt: since }, NOW_MS)
    expect(text('Todo')).toBe('만든 지 47분')
    expect(text('Claimed')).toBe('맡은 지 47분')
    expect(text('InProgress')).toBe('시작한 지 47분')
    expect(text('AwaitingVerification')).toBe('47분째 검증 대기')
    expect(text('Done')).toBe('47분 전 완료')
    expect(text('Cancelled')).toBe('47분 전 취소')
  })

  it('says nothing for a Task with no time', () => {
    expect(taskStateAgeText({ status: 'InProgress', updatedAt: null }, NOW_MS)).toBeNull()
  })

  it('reads a time ahead of this clock as no wait, not a negative one', () => {
    const ahead = new Date(NOW_MS + MINUTE_MS).toISOString()
    expect(taskStateAgeText({ status: 'AwaitingVerification', updatedAt: ahead }, NOW_MS)).toBe('0초째 검증 대기')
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
    const view = render(h(TaskStateAge, { task: { status: 'AwaitingVerification', updatedAt: isoBefore(47 * MINUTE_MS) } }))
    expect(age(view.container)?.textContent).toBe('47분')
    expect(age(view.container)?.title).toBe('47분째 검증 대기')

    act(() => {
      vi.advanceTimersByTime(20 * MINUTE_MS)
    })
    expect(age(view.container)?.textContent).toBe('1시간')
    expect(age(view.container)?.title).toBe('1시간째 검증 대기')
  })

  it('draws nothing for a Task with no time', () => {
    const view = render(h(TaskStateAge, { task: { status: 'InProgress', updatedAt: null } }))
    expect(age(view.container)).toBeNull()
  })
})
