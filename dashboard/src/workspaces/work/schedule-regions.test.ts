import { describe, expect, it, vi } from 'vitest'
import { WEEK_DAYS } from './schedule-calendar'
import { editRuns, newWhenEdit, nextRuns, storedWhenEdit, whenEditArguments, type When } from './schedule-when'

const newYork = 'America/New_York'

function daily(zone: string, hour: number, minute: number, from: string | null = null): When {
  return { kind: 'weekly', days: WEEK_DAYS, hours: [hour], minute, second: 17, zone, from }
}

function preview(when: When, after: string, count: number) {
  return nextRuns(when, Date.parse(after), count)?.map((at) => new Date(at).toISOString())
}

describe('regional calendar rules', () => {
  it('keeps both the chosen date and the resulting UTC instant in years the server accepts', () => {
    const now = '9999-12-30T00:00:00Z'
    expect(preview(daily('-05:00', 22, 30, '9999-12-31'), now, 1)).toEqual([])
    expect(preview(daily('+09:00', 0, 30, '9999-12-31'), now, 2)).toEqual(['9999-12-30T15:30:17.000Z'])
  })
  it('starts with a region even on a day when a fixed offset shows the same clock', () => {
    const options = new Intl.DateTimeFormat().resolvedOptions()
    const browser = vi.spyOn(Intl.DateTimeFormat.prototype, 'resolvedOptions')
      .mockReturnValueOnce({ ...options, timeZone: newYork })
    try {
      const edit = newWhenEdit(Date.parse('2024-01-01T12:00:00Z'))
      expect(edit.draft.weekly.zone).toBe(newYork)
    } finally {
      browser.mockRestore()
    }
  })

  it('skips a missing hour, a missing half-hour and an entire missing start date', () => {
    expect(preview(daily(newYork, 2, 30), '2024-03-09T07:30:17Z', 1)).toEqual(['2024-03-11T06:30:17.000Z'])
    expect(preview(daily('Australia/Lord_Howe', 2, 15, '2024-10-06'), '2024-09-01T00:00:00Z', 1))
      .toEqual(['2024-10-06T15:15:17.000Z'])
    expect(preview(daily('Pacific/Apia', 9, 0, '2011-12-30'), '2011-12-25T00:00:00Z', 1))
      .toEqual(['2011-12-30T19:00:17.000Z'])
  })

  it('uses the earlier instant and never repeats it when the clock passes the same time again', () => {
    const cron: When = { kind: 'cron', expression: '30 1 * * *', zone: newYork, from: null }
    const following = '2024-11-04T06:30:00.000Z'
    expect(preview(cron, '2024-11-03T05:00:00Z', 2)).toEqual(['2024-11-03T05:30:00.000Z', following])
    expect(preview(cron, '2024-11-03T05:30:00Z', 1)).toEqual([following])
    expect(preview(cron, '2024-11-03T06:15:00Z', 1)).toEqual([following])
  })

  it('finds no instant when every selected date has a gap at that time', () => {
    const cron: When = { kind: 'cron', expression: '0 2 8-14 3 */7', zone: newYork, from: null }
    expect(preview(cron, '2024-01-01T00:00:00Z', 1)).toEqual([])
    expect(preview({ ...cron, zone: '-05:00' }, '2024-01-01T00:00:00Z', 1)).toEqual(['2024-03-10T07:00:00.000Z'])
  })

  it.each([
    { kind: 'daily', hour: 0, minute: 15, second: 0, zone: newYork } as const,
    { kind: 'cron', expression: '15 0 * * *', zone: newYork } as const,
  ])('does not turn a saved $kind run into the previous day on a different clock', repeat => {
    const now = Date.parse('2027-01-02T00:00:00Z')
    // Midnight plus fifteen minutes with a -03:00 offset. The browser sees
    // 23:15 on June 30. Neither that day nor "start now" is a valid guess.
    const due = '2027-07-01T03:15:00Z'
    const edit = storedWhenEdit({
      repeat, nextDueAt: due, dueAt: null, expiresAt: null, expiresAtUnix: null,
    }, now)
    if (edit === null) throw new Error('could not open the schedule')
    expect(whenEditArguments(edit, now)).toEqual({ ok: true, value: {} })
    expect(editRuns(edit, now, 2).storedDue).toBe(Date.parse(due))
    expect(edit.draft.weekly.from).toBeNull()
    const weekly = { ...edit.draft.weekly, minute: 30 }
    const change = (from: string | null) =>
      whenEditArguments({ ...edit, draft: { ...edit.draft, weekly: { ...weekly, from } } }, now)
    expect(change(null).ok).toBe(false)
    expect(change('2027-07-01')).toMatchObject({
      ok: true, value: { recurrence_minute: 30, recurrence_start_date: '2027-07-01' },
    })
  })

  it('uses the offset on the stored run to recover its date and keeps that run until an edit', () => {
    const now = Date.parse('2024-01-02T00:00:00Z')
    const due = '2024-07-01T04:30:17Z'
    const edit = storedWhenEdit({
      repeat: { kind: 'daily', hour: 0, minute: 30, second: 17, zone: newYork },
      nextDueAt: due, dueAt: null, expiresAt: null, expiresAtUnix: null,
    }, now)
    if (edit === null) throw new Error('could not open the schedule')
    expect(edit.draft.weekly.from).toBe('2024-07-01')
    expect(editRuns(edit, now, 2)).toEqual({
      storedDue: Date.parse(due), preview: [Date.parse('2024-07-02T04:30:17Z')],
    })
    expect(whenEditArguments(edit, now)).toEqual({ ok: true, value: {} })
    const weekly = { ...edit.draft.weekly, minute: 15 }
    expect(whenEditArguments({ ...edit, draft: { ...edit.draft, weekly } }, now)).toEqual({
      ok: true,
      value: {
        recurrence_kind: 'daily', recurrence_hour: 0, recurrence_minute: 15, recurrence_second: 17,
        recurrence_timezone: newYork, recurrence_start_date: '2024-07-01',
      },
    })
  })
})
