import { describe, expect, it } from 'vitest'
import { INTERVAL_STOPS, intervalPosition } from './interval-slider'
import type { ScheduleRepeat } from './schedule-observation'
import {
  addTime, chosenWhen, cronOf, editRuns, moveFirst, moveTime, newWhenEdit, nextRuns, onDays, removeTime, storedWhenEdit,
  turnWhen, weeklyOfCron, whenEditArguments, type EveryWhen, type WeeklyWhen, type WhenDraft, type WhenEdit,
} from './schedule-when'
import { repeatWords, runWords } from './schedule-words'
import { zoneChoices } from './schedule-zone'

// A Thursday evening on this computer's calendar, wherever the test runs.
const NOW = new Date(2026, 11, 24, 21, 17, 40).getTime()
const localIso = (...at: [number, number, number, number, number]) => new Date(...at).toISOString()

const row = (repeat: ScheduleRepeat | null, nextDueAt: string | null = null) =>
  ({ repeat, nextDueAt, dueAt: null, expiresAt: null, expiresAtUnix: null })
const stored = (repeat: ScheduleRepeat, nextDueAt: string | null = null): WhenEdit => {
  const edit = storedWhenEdit(row(repeat, nextDueAt), NOW)
  if (edit === null) throw new Error('the rule did not read')
  return edit
}
const saved = (edit: WhenEdit, change: (draft: WhenDraft) => WhenDraft = (draft) => draft) =>
  whenEditArguments({ ...edit, draft: change(edit.draft) }, NOW)
const weekly = (change: Partial<WeeklyWhen> = {}): WeeklyWhen =>
  ({ kind: 'weekly', days: [1, 2, 3, 4, 5], hours: [9], minute: 0, second: 0, zone: 'Asia/Seoul', from: null, ...change })
const every = (seconds: number, first: number | null = null): EveryWhen => ({ kind: 'every', seconds, first })
const toKst = (draft: WhenDraft): WhenDraft => ({ ...draft, weekly: { ...draft.weekly, zone: 'KST' } })

describe('a cron rule as week days and times', () => {
  const read = (expression: string) => weeklyOfCron({ expression, zone: 'UTC', from: null })

  it('reads the rules that only name them and leaves the others as text', () => {
    expect(read('15 9 * * 1-5')).toEqual(weekly({ minute: 15, zone: 'UTC' }))
    expect(read('0 8,18 * * *')?.hours).toEqual([8, 18])
    expect(read('0 */6 * * 7')).toEqual(weekly({ days: [0], hours: [0, 6, 12, 18], zone: 'UTC' }))
    expect(read('0 9 * * 5,1-2')?.days).toEqual([1, 2, 5])
    for (const expression of [
      '30 10 1 * *', '*/15 8-21 * * *', '0 0 * 1 *', '0 * * * *', '0 9 * *', '0 24 * * *', '0 9 * * 8', '0 9 * * 5-1', '0 9/2 * * *', '',
    ]) expect(read(expression), expression).toBeNull()
  })

  it('writes back the rule it read', () => {
    for (const expression of ['15 9 * * 1-5', '0 8,18 * * *', '0 9 * * 6,0', '5 8 * * 1']) {
      // Another zone is a change, so the rule is written out again.
      expect(saved(stored({ kind: 'cron', expression, zone: 'UTC' }), toKst))
        .toEqual({ ok: true, value: { recurrence_kind: 'cron', recurrence_cron: expression, recurrence_timezone: 'KST' } })
    }
  })

  it('shows the week days as text until the text is changed, and takes a text that names them back', () => {
    const daily = stored({ kind: 'daily', hour: 9, minute: 5, second: 30, zone: 'UTC' })
    const looked = turnWhen(daily.draft, 'cron')
    expect(chosenWhen(looked)).toMatchObject({ kind: 'weekly', second: 30 })
    expect(saved(daily, () => looked)).toEqual({ ok: true, value: {} })
    const written = (expression: string): WhenDraft => ({ ...looked, cron: { kind: 'cron', expression, zone: 'UTC', from: null } })
    expect(turnWhen(written('0 7 * * 6'), 'weekly')).toMatchObject({ kind: 'weekly', cron: null, weekly: { days: [6], hours: [7] } })
    // A rule that says more stays with the cron way.
    const monthly = turnWhen(turnWhen(written('0 0 1 * *'), 'weekly'), 'cron')
    expect(chosenWhen(monthly)).toMatchObject({ kind: 'cron', expression: '0 0 1 * *' })
  })
})

describe('what is sent for a time', () => {
  it('sends nothing for a stored time that was only looked at', () => {
    const daily: ScheduleRepeat = { kind: 'daily', hour: 9, minute: 5, second: 30, zone: 'UTC' }
    expect(saved(stored(daily))).toEqual({ ok: true, value: {} })
    expect(saved(stored(daily), (draft) => turnWhen(turnWhen(draft, 'cron'), 'weekly'))).toEqual({ ok: true, value: {} })
    expect(saved(stored({ kind: 'one_shot' }, localIso(2026, 11, 20, 9, 0)))).toEqual({ ok: true, value: {} })
    // One time dragged past the other and back is the same rule, whatever order the two are left in.
    const twice = stored({ kind: 'cron', expression: '0 8,18 * * *', zone: 'UTC' })
    expect(saved(twice, (draft) => ({ ...draft, weekly: { ...draft.weekly, hours: [18, 8] } }))).toEqual({ ok: true, value: {} })
  })

  it('sends one time of every day to the second, and any other choice of days as cron', () => {
    const edit = stored({ kind: 'daily', hour: 9, minute: 5, second: 30, zone: 'UTC' })
    expect(saved(edit, toKst)).toEqual({
      ok: true,
      value: {
        recurrence_kind: 'daily', recurrence_hour: 9, recurrence_minute: 5, recurrence_second: 30, recurrence_timezone: 'KST',
      },
    })
    const weekend = saved(edit, (draft) => ({ ...draft, weekly: onDays(draft.weekly, [0, 6]) }))
    expect(weekend).toEqual({
      ok: true, value: { recurrence_kind: 'cron', recurrence_cron: '5 9 * * 6,0', recurrence_timezone: 'UTC' },
    })
    // Back on every day, the seconds cron could not keep do not come back.
    expect(onDays(onDays(edit.draft.weekly, [0, 6]), [0, 1, 2, 3, 4, 5, 6]).second).toBe(0)
  })

  it('keeps the day a rule was set to start on, which the server only knows as its next run', () => {
    const start = '2027-01-04T09:00:00.000Z'
    const daily = stored({ kind: 'daily', hour: 9, minute: 0, second: 0, zone: 'UTC' }, start)
    expect(daily.draft.weekly.from).toBe('2027-01-04')
    expect(saved(daily)).toEqual({ ok: true, value: {} })
    expect(saved(daily, (draft) => ({ ...draft, weekly: moveTime(draft.weekly, 0, 8 * 60) }))).toMatchObject({
      ok: true, value: { recurrence_kind: 'daily', recurrence_hour: 8, recurrence_start_date: '2027-01-04' },
    })
    const cron = stored({ kind: 'cron', expression: '30 10 1 * *', zone: 'UTC' }, '2027-03-01T10:30:00.000Z')
    expect(cron.draft.cron?.from).toBe('2027-03-01')
    const moved = (expression: string) => saved(cron, (draft) => ({ ...draft, cron: { ...draft.cron!, expression } }))
    expect(moved('0 7 1 * *')).toEqual({
      ok: true,
      value: { recurrence_kind: 'cron', recurrence_cron: '0 7 1 * *', recurrence_timezone: 'UTC', recurrence_start_date: '2027-03-01' },
    })
    // A start day is never dropped without a word.
    expect(moved('0 7 30 2 *').ok).toBe(false)
    const dueTomorrow = stored({ kind: 'daily', hour: 9, minute: 0, second: 0, zone: 'UTC' }, '2026-12-25T09:00:00.000Z')
    expect(dueTomorrow.draft.weekly.from).toBeNull()
  })

  it('runs first when the server has it, whatever the rule names, until the time is changed', () => {
    const runs = (edit: WhenEdit) => editRuns(edit, NOW, 3)
    const twiceADay = stored({ kind: 'cron', expression: '0 9,18 * * *', zone: 'UTC' }, '2026-12-27T18:00:00.000Z')
    expect(runs(twiceADay)).toEqual({
      storedDue: Date.parse('2026-12-27T18:00:00.000Z'),
      preview: ['2026-12-28T09:00:00.000Z', '2026-12-28T18:00:00.000Z'].map(Date.parse),
    })
    const inTenMinutes = stored({ kind: 'daily', hour: 9, minute: 0, second: 0, zone: 'UTC' }, new Date(NOW + 600_000).toISOString())
    expect(runs(inTenMinutes).storedDue).toBe(NOW + 600_000)
    const changed = { ...inTenMinutes, draft: toKst(inTenMinutes.draft) }
    expect(runs(changed)).toEqual({ storedDue: null, preview: nextRuns(chosenWhen(changed.draft), NOW, 3) })
    const unsupported = { ...twiceADay.draft, cron: { ...twiceADay.draft.cron, zone: 'Unsupported/Zone' } }
    expect(runs({ ...twiceADay, stored: unsupported, draft: unsupported })).toEqual({
      storedDue: Date.parse('2026-12-27T18:00:00.000Z'), preview: null,
    })
  })

  it('carries the expiry with a new time, which the server would otherwise drop', () => {
    const edit = storedWhenEdit({
      ...row({ kind: 'interval', seconds: 1800 }, localIso(2026, 11, 24, 21, 30)), expiresAt: '2027-01-15T08:00:00.000Z',
    }, NOW)!
    expect(saved(edit, (draft) => ({ ...draft, every: { ...draft.every, seconds: 3600 } }))).toEqual({
      ok: true,
      value: {
        recurrence_kind: 'interval', recurrence_interval_sec: 3600, due_at_iso: localIso(2026, 11, 24, 21, 30),
        expires_at_unix: 1_800_000_000,
      },
    })
  })

  it('refuses a time that has passed, no week day, an empty cron rule and no interval', () => {
    const edit = newWhenEdit(NOW)
    expect(saved(edit)).toEqual({ ok: true, value: { recurrence_kind: 'one_shot', due_at_iso: localIso(2026, 11, 24, 22, 0) } })
    const refused = (change: (draft: WhenDraft) => WhenDraft) => expect(saved(edit, change).ok).toBe(false)
    refused((draft) => ({ ...draft, once: { kind: 'once', at: NOW } }))
    refused((draft) => ({ ...draft, kind: 'weekly', weekly: onDays(draft.weekly, []) }))
    refused((draft) => ({ ...draft, kind: 'cron', cron: { kind: 'cron', expression: ' ', zone: 'UTC', from: null } }))
    refused((draft) => ({ ...draft, kind: 'every', every: { ...draft.every, seconds: null } }))
    // A run in the year 33 million is past the last day a clock here can hold.
    refused((draft) => ({ ...draft, kind: 'every', every: every(1e15, NOW - 1) }))
    expect(nextRuns(every(1e15), NOW, 3)).toHaveLength(1)
  })

  it('leaves a time alone when its rule did not read', () => {
    expect(storedWhenEdit(row(null, localIso(2026, 11, 25, 9, 0)), NOW)).toBeNull()
    expect(storedWhenEdit(row({ kind: 'one_shot' }), NOW)).toBeNull()
  })
})

describe('a repeat', () => {
  const first = (when: EveryWhen) => new Date(nextRuns(when, NOW, 1)![0]!).toISOString()

  it('starts on a round time unless a first run is set, and moves a passed one on by whole intervals', () => {
    expect(first(every(1800))).toBe(localIso(2026, 11, 24, 21, 30))
    expect(first(every(6 * 3600))).toBe(localIso(2026, 11, 25, 0, 0))
    expect(first(every(7 * 86_400))).toBe(localIso(2026, 11, 25, 0, 0))
    expect(first(every(6 * 3600, new Date(2026, 11, 24, 3, 20).getTime()))).toBe(localIso(2026, 11, 24, 21, 20))
    expect(first(every(6 * 3600, new Date(2026, 11, 25, 3, 20).getTime()))).toBe(localIso(2026, 11, 25, 3, 20))
  })

  it('sets the time of the first run without losing the day it was set for', () => {
    const moved = (seconds: number, start: number | null, minute: number) => first(moveFirst(every(seconds, start), NOW, minute))
    // Within the day any clock time is ahead: today's, or tomorrow's once it has passed.
    expect(moved(6 * 3600, null, 22 * 60)).toBe(localIso(2026, 11, 24, 22, 0))
    expect(moved(6 * 3600, null, 8 * 60)).toBe(localIso(2026, 11, 25, 8, 0))
    const later = new Date(2027, 0, 5, 9, 0).getTime()
    expect(moved(6 * 3600, later, 8 * 60)).toBe(localIso(2027, 0, 5, 8, 0))
    expect(moved(2 * 86_400, later, 8 * 60)).toBe(localIso(2027, 0, 5, 8, 0))
    expect(moved(2 * 86_400, null, 22 * 60)).toBe(localIso(2026, 11, 25, 22, 0))
  })

  it('puts an interval on the slider where its size is, on a stop or between two', () => {
    expect(INTERVAL_STOPS.map(intervalPosition)).toEqual(INTERVAL_STOPS.map((_, i) => i))
    expect(intervalPosition(1)).toBe(0)
    expect(intervalPosition(30 * 86_400)).toBe(INTERVAL_STOPS.length - 1)
    const between = intervalPosition(240)
    expect(between).toBeGreaterThan(2)
    expect(between).toBeLessThan(3)
  })
})

describe('the runs of a rule', () => {
  // 2026-12-24 is a Thursday. 23:30 UTC is already Friday 08:30 in Seoul.
  const from = Date.parse('2026-12-24T23:30:00Z')
  const runs = (when: Parameters<typeof nextRuns>[0]) => nextRuns(when, from, 3)?.map((at) => new Date(at).toISOString())

  it('are named on the clock of the rule\'s own zone', () => {
    expect(runs(weekly())).toEqual(['2026-12-25T00:00:00.000Z', '2026-12-28T00:00:00.000Z', '2026-12-29T00:00:00.000Z'])
    expect(runs(weekly({ zone: 'UTC', days: [4], hours: [23, 8], minute: 45 })))
      .toEqual(['2026-12-24T23:45:00.000Z', '2026-12-31T08:45:00.000Z', '2026-12-31T23:45:00.000Z'])
    expect(runs(weekly({ from: '2027-01-02' })))
      .toEqual(['2027-01-04T00:00:00.000Z', '2027-01-05T00:00:00.000Z', '2027-01-06T00:00:00.000Z'])
    expect(runs(weekly({ days: [] }))).toEqual([])
    expect(runs(weekly({ zone: 'Europe/Paris' }))?.[0]).toBe('2026-12-25T08:00:00.000Z')
    expect(runs(weekly({ zone: 'Europe/Unknown' }))).toBeUndefined()
  })

  it('follow a cron rule the way the server reads it', () => {
    const cron = (expression: string) => runs({ kind: 'cron', expression, zone: 'UTC', from: null })
    expect(cron('*/15 8-21 * * *')).toEqual(['2026-12-25T08:00:00.000Z', '2026-12-25T08:15:00.000Z', '2026-12-25T08:30:00.000Z'])
    // The 1st or a Monday; with a field that starts at every value, both.
    expect(cron('0 9 1 * 1')).toEqual(['2026-12-28T09:00:00.000Z', '2027-01-01T09:00:00.000Z', '2027-01-04T09:00:00.000Z'])
    expect(cron('0 9 */10 * 1')).toEqual(['2027-01-11T09:00:00.000Z', '2027-02-01T09:00:00.000Z', '2027-03-01T09:00:00.000Z'])
    expect(cron('0 0 29 2 *')).toEqual(['2028-02-29T00:00:00.000Z', '2032-02-29T00:00:00.000Z', '2036-02-29T00:00:00.000Z'])
    expect(cron('0 0 30 2 *')).toEqual([])
    expect(cron('0 9 * * MON')).toBeUndefined()
    expect(cron('59 23 * * *')?.[0]).toBe('2026-12-24T23:59:00.000Z')
  })
})

describe('the times of a week', () => {
  it('moves one time and gives its minute to the others, which one cron rule must share', () => {
    const moved = moveTime(weekly({ hours: [8, 18] }), 0, 19 * 60 + 30)
    expect(moved).toMatchObject({ hours: [19, 18], minute: 30 })
    expect(cronOf(moved)).toBe('30 18,19 * * 1-5')
    expect(cronOf(moveTime(moved, 0, 18 * 60))).toBe('0 18 * * 1-5')
    expect(moveTime(weekly({ days: [1, 2, 3, 4, 5, 6, 0] }), 0, 60, 15).second).toBe(15)
    expect(moveTime(weekly(), 0, 60, 15).second).toBe(0)
  })

  it('adds a time in the widest gap and always keeps one', () => {
    expect(addTime(weekly()).hours).toEqual([9, 21])
    expect(addTime(weekly({ hours: [6, 20] })).hours).toEqual([6, 13, 20])
    expect(addTime(weekly({ hours: [20, 22] })).hours).toEqual([9, 20, 22])
    expect(removeTime(weekly({ hours: [8, 18] }), 0).hours).toEqual([18])
    expect(removeTime(weekly(), 0).hours).toEqual([9])
  })
})

it('keeps fixed offsets independent of the browser clock and offers the names a rule has had', () => {
  const midnight = Date.parse('2024-03-10T00:00:00Z')
  const first = (zone: string) => nextRuns(weekly({ days: [0, 1], zone }), midnight, 1)?.[0]
  expect(first('UTC-03:30')).toBe(Date.parse('2024-03-10T12:30:00Z'))
  expect(first(' +05:45 ')).toBe(Date.parse('2024-03-10T03:15:00Z'))
  for (const zone of ['KST', 'Asia/Seoul', '+09:00']) expect(first(zone)).toBe(Date.parse('2024-03-11T00:00:00Z'))
  for (const zone of ['+9:00', '+24:00', '09:00', 'utc', '']) expect(first(zone)).toBeUndefined()
  const choices = zoneChoices('US/Eastern', '+05:45')
  expect(choices).toContain('US/Eastern')
  expect(choices).toContain('+05:45')
  expect(new Set(choices).size).toBe(choices.length)
})

it('names the day of a run, with its year once the same date comes sooner', () => {
  const said = (...at: [number, number, number, number, number]) => runWords(new Date(...at).getTime(), NOW)
  expect(said(2026, 11, 24, 22, 0)).toBe('오늘 22:00')
  expect(said(2026, 11, 25, 9, 5)).toBe('내일 09:05')
  expect(said(2027, 0, 4, 9, 0)).toBe('1월 4일 (월) 09:00')
  expect(said(2028, 1, 29, 0, 0)).toBe('2028년 2월 29일 (화) 00:00')
})

it('names the days and times of a rule, and its zone only where the clock differs', () => {
  const cron = (expression: string, here = 'Asia/Seoul') => repeatWords({ kind: 'cron', expression, zone: 'Asia/Seoul' }, here)
  expect(cron('15 9 * * 1-5')).toBe('평일 09:15')
  expect(cron('0 8,18 * * *')).toBe('매일 08:00·18:00')
  expect(cron('0 10 * * 0,6')).toBe('주말 10:00')
  expect(cron('0 20 * * 2,4')).toBe('화·목 20:00')
  expect(cron('30 10 1 * *')).toBe('cron 30 10 1 * *')
  expect(cron('15 9 * * 1-5', 'UTC')).toBe('평일 09:15 Asia/Seoul')
})
