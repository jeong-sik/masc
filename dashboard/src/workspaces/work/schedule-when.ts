/**
 * When a schedule runs, the way a person sets it: on one date, on chosen week days at chosen hours, every so often,
 * or by a cron rule written out.
 *
 * The server keeps a time of every day and a cron rule apart. A cron rule that only names week days and hours says
 * the same kind of thing as a time of every day, so both are `weekly` here. The cron way shows that rule as text, and
 * holds a rule of its own once the text is changed.
 *
 * Instants are milliseconds since the epoch.
 */
import { daysAhead, MS_PER_DAY, readInstantMs, SECONDS_PER_DAY, SECONDS_PER_HOUR, SECONDS_PER_MINUTE } from '../../lib/format-time'
import { err, ok, type Result } from '../../lib/result'
import {
  calendarRuns, cronFields, cronNumbers, cronWeekDays, inWeekOrder, readCron, sameDays, WEEK_DAYS, WORK_DAYS,
  type CalendarRule, type WeekDay,
} from './schedule-calendar'
import type { ScheduleRow } from './schedule-observation'
import { hereZone, MINUTE_MS, zoneDay, zoneOffset } from './schedule-zone'

/** More times a day than this do not fit the ruler as handles; such a rule stays text. */
export const MAX_TIMES_A_DAY = 6

export interface OnceWhen {
  readonly kind: 'once'
  readonly at: number
}

/** What a rule on a calendar has beside its days and times. */
export interface CalendarPlace {
  readonly zone: string
  /** The first day it may run, `2027-01-04` in its zone. Null runs on the next day the rule names. */
  readonly from: string | null
}

export interface WeeklyWhen extends CalendarPlace {
  readonly kind: 'weekly'
  readonly days: readonly WeekDay[]
  /** In the order they were set: two can stand on one hour while one is dragged past the other. */
  readonly hours: readonly number[]
  /** One minute for every hour: a cron rule cannot say 08:00 and 18:30. */
  readonly minute: number
  readonly second: number
}

export interface EveryWhen {
  readonly kind: 'every'
  /** Null while no interval is written. */
  readonly seconds: number | null
  /** Null counts from midnight, so 30 minutes means on the hour and on the half hour. */
  readonly first: number | null
}

export interface CronWhen extends CalendarPlace {
  readonly kind: 'cron'
  readonly expression: string
}

export type When = OnceWhen | WeeklyWhen | EveryWhen | CronWhen

/** What is set for each way of saying when, so that looking at another way loses nothing. */
export interface WhenDraft {
  readonly kind: When['kind']
  readonly once: OnceWhen
  readonly weekly: WeeklyWhen
  readonly every: EveryWhen
  /** Null while the rule is the one the week days say. */
  readonly cron: CronWhen | null
}

export function chosenWhen(draft: WhenDraft): When {
  return draft.kind === 'cron' ? draft.cron ?? draft.weekly : draft[draft.kind]
}

function newWhen(now: number): WhenDraft {
  const nextHour = new Date(now)
  nextHour.setHours(nextHour.getHours() + 1, 0, 0, 0)
  return {
    kind: 'once',
    once: { kind: 'once', at: nextHour.getTime() },
    weekly: { kind: 'weekly', days: WORK_DAYS, hours: [9], minute: 0, second: 0, zone: hereZone(), from: null },
    every: { kind: 'every', seconds: SECONDS_PER_HOUR, first: null },
    cron: null,
  }
}

/** The day somebody chose for a stored rule to start on: its next run is later than the rule's own. */
function storedStart(when: WeeklyWhen | CronWhen, due: number | null, now: number): string | null {
  const offset = zoneOffset(when.zone)
  const [next] = nextRuns(when, now, 1) ?? []
  return offset === null || due === null || next === undefined || due <= next ? null : zoneDay(due, offset)
}

function storedWhen(row: Pick<ScheduleRow, 'repeat' | 'nextDueAt' | 'dueAt'>, now: number): WhenDraft | null {
  const { repeat } = row
  if (repeat === null) return null
  const fresh = newWhen(now)
  const due = readInstantMs(row.nextDueAt ?? row.dueAt)
  switch (repeat.kind) {
    case 'one_shot':
      return due === null ? null : { ...fresh, once: { kind: 'once', at: due } }
    case 'interval':
      return { ...fresh, kind: 'every', every: { kind: 'every', seconds: repeat.seconds, first: due } }
    case 'daily': {
      const { hour, minute, second, zone } = repeat
      const weekly: WeeklyWhen = { kind: 'weekly', days: WEEK_DAYS, hours: [hour], minute, second, zone, from: null }
      return { ...fresh, kind: 'weekly', weekly: { ...weekly, from: storedStart(weekly, due, now) } }
    }
    case 'cron': {
      const { expression, zone } = repeat
      const rule: CronWhen = { kind: 'cron', expression, zone, from: null }
      const cron = { ...rule, from: storedStart(rule, due, now) }
      const weekly = weeklyOfCron(cron)
      return weekly === null ? { ...fresh, kind: 'cron', cron } : { ...fresh, kind: 'weekly', weekly }
    }
  }
}

/** Another way of saying when. A written cron rule that only names week days and hours goes along to them. */
export function turnWhen(draft: WhenDraft, kind: When['kind']): WhenDraft {
  const weekly = kind === 'weekly' && draft.cron !== null ? weeklyOfCron(draft.cron) : null
  return weekly === null ? { ...draft, kind } : { ...draft, kind, weekly, cron: null }
}

function hoursInOrder(hours: readonly number[]): readonly number[] {
  return [...new Set(hours)].sort((a, b) => a - b)
}

/** Whether the rule is one time of every day, which the server keeps without cron and to the second. */
function isDaily({ days, hours }: WeeklyWhen): boolean {
  return inWeekOrder(days).length === WEEK_DAYS.length && hoursInOrder(hours).length === 1
}

/** The rule without seconds, unless it is one that can keep them. */
function secondsKept(weekly: WeeklyWhen): WeeklyWhen {
  return isDaily(weekly) ? weekly : { ...weekly, second: 0 }
}

/** The week days and times as a cron rule, which has no seconds. */
export function cronOf(weekly: WeeklyWhen): string {
  const days = inWeekOrder(weekly.days)
  const field = days.length === WEEK_DAYS.length ? '*' : sameDays(days, WORK_DAYS) ? '1-5' : days.join(',')
  return `${weekly.minute} ${hoursInOrder(weekly.hours).join(',')} * * ${field}`
}

/** A cron rule that only names week days and hours, or null for one that says more. */
export function weeklyOfCron({ expression, zone, from }: Omit<CronWhen, 'kind'>): WeeklyWhen | null {
  const [minute, hour, date, month, day] = cronFields(expression) ?? []
  if (minute === undefined || hour === undefined || day === undefined || date !== '*' || month !== '*') return null
  const minutes = cronNumbers(minute, 0, 59)
  const hours = cronNumbers(hour, 0, 23)
  const days = cronWeekDays(day)
  if (minutes === null || hours === null || days === null || !/^\d+$/.test(minute) || hours.length > MAX_TIMES_A_DAY) return null
  return { kind: 'weekly', days, hours, minute: Number(minute), second: 0, zone, from }
}

export function onDays(weekly: WeeklyWhen, days: readonly WeekDay[]): WeeklyWhen {
  return secondsKept({ ...weekly, days: inWeekOrder(days) })
}

/** Moves one of the times. The others keep their hour and take its minute. */
export function moveTime(weekly: WeeklyWhen, index: number, dayMinute: number, second = 0): WeeklyWhen {
  const hour = Math.floor(dayMinute / 60)
  return secondsKept({ ...weekly, hours: weekly.hours.map((h, i) => (i === index ? hour : h)), minute: dayMinute % 60, second })
}

/** Adds a time in the middle of the longest stretch of the day without one. */
export function addTime(weekly: WeeklyWhen): WeeklyWhen {
  const hours = hoursInOrder(weekly.hours)
  let [start, gap] = [0, 0]
  hours.forEach((hour, i) => {
    const next = hours[i + 1] ?? (hours[0] ?? hour) + 24
    if (next - hour > gap) [start, gap] = [hour, next - hour]
  })
  return secondsKept({ ...weekly, hours: hoursInOrder([...hours, Math.floor(start + gap / 2) % 24]) })
}

export function removeTime(weekly: WeeklyWhen, index: number): WeeklyWhen {
  return weekly.hours.length === 1 ? weekly : { ...weekly, hours: weekly.hours.filter((_, i) => i !== index) }
}

export function minuteOfDay(at: number): number {
  const date = new Date(at)
  return date.getHours() * 60 + date.getMinutes()
}

/** The same day on this browser's calendar at another time. A time that day's clock skips is the one that far away on it. */
export function atClock(at: number, dayMinute: number, second = 0): number {
  const to = new Date(at).setHours(0, dayMinute, second, 0)
  return minuteOfDay(to) === dayMinute ? to : at + (dayMinute - minuteOfDay(at)) * MINUTE_MS
}

function beatAfter(from: number, period: number, now: number): number {
  return from > now ? from : from + (Math.floor((now - from) / period) + 1) * period
}

/** The first run of a repeat after `now`. A first run that was set and has passed moves on by whole intervals. */
export function firstBeat({ seconds, first }: EveryWhen, now: number): number {
  const period = (seconds ?? SECONDS_PER_DAY) * 1000
  return first === null
    ? beatAfter(new Date(now).setHours(0, 0, 0, 0), Math.min(period, MS_PER_DAY), now)
    : beatAfter(first, period, now)
}

/**
 * Sets the time of day a repeat first runs at. A repeat of a day or longer keeps the day it starts on, and so does a
 * shorter one that starts later than tomorrow. Any other starts at the next such time.
 */
export function moveFirst(every: EveryWhen, now: number, dayMinute: number, second = 0): EveryWhen {
  const first = firstBeat(every, now)
  const keepsDay = (every.seconds ?? 0) >= SECONDS_PER_DAY || daysAhead(first / 1000, now / 1000) > 1
  const day = keepsDay ? first : now
  const at = atClock(day, dayMinute, second)
  if (at > now) return { ...every, first: at }
  const next = new Date(day)
  next.setDate(next.getDate() + 1)
  return { ...every, first: atClock(next.getTime(), dayMinute, second) }
}

function weeklyRule({ days, hours, minute, second }: WeeklyWhen): CalendarRule {
  return {
    weekDays: days,
    date: null,
    times: hoursInOrder(hours).map((hour) => (hour * 60 + minute) * SECONDS_PER_MINUTE + second),
  }
}

/** The next runs after `now`, or null for a rule that does not read. */
export function nextRuns(when: When, now: number, count: number): readonly number[] | null {
  switch (when.kind) {
    case 'once':
      return when.at > now ? [when.at] : []
    case 'every': {
      const { seconds } = when
      if (seconds === null) return []
      const first = firstBeat(when, now)
      // An interval of centuries reaches past the last day a `Date` holds.
      return Array.from({ length: count }, (_, i) => first + i * seconds * 1000).filter((at) => !Number.isNaN(new Date(at).getTime()))
    }
    case 'weekly':
    case 'cron': {
      const rule = when.kind === 'weekly' ? weeklyRule(when) : readCron(when.expression)
      const offset = zoneOffset(when.zone)
      if (rule === null || offset === null) return null
      const start = when.from === null ? now : Math.max(now, Date.parse(`${when.from}T00:00:00Z`) - offset * MINUTE_MS - 1)
      return calendarRuns(rule, offset, start, count)
    }
  }
}

/** The arguments the schedule tools take for it, or what is still missing. */
function whenArguments(when: When, now: number): Result<Record<string, unknown>, string> {
  const [next] = nextRuns(when, now, 1) ?? []
  const due = next === undefined ? undefined : new Date(next).toISOString()
  switch (when.kind) {
    case 'once':
      return due === undefined
        ? err('이미 지난 시각입니다. 앞으로 올 시각을 고르세요.')
        : ok({ recurrence_kind: 'one_shot', due_at_iso: due })
    case 'every':
      if (when.seconds === null) return err('반복 간격을 적으세요.')
      return due === undefined
        ? err('간격이 너무 깁니다. 더 짧게 적으세요.')
        : ok({ recurrence_kind: 'interval', recurrence_interval_sec: when.seconds, due_at_iso: due })
    case 'weekly': {
      if (when.days.length === 0) return err('요일을 하나 이상 고르세요.')
      return startingOn(when, due, isDaily(when)
        ? {
            recurrence_kind: 'daily',
            recurrence_hour: when.hours[0],
            recurrence_minute: when.minute,
            recurrence_second: when.second,
          }
        : { recurrence_kind: 'cron', recurrence_cron: cronOf(when) })
    }
    case 'cron': {
      const expression = when.expression.trim()
      return expression === ''
        ? err('cron 규칙을 적으세요.')
        : startingOn(when, due, { recurrence_kind: 'cron', recurrence_cron: expression })
    }
  }
}

/** The server starts a calendar rule on its next day by itself, so the first run is sent only for a chosen day. */
function startingOn({ zone, from }: CalendarPlace, due: string | undefined, rule: Record<string, unknown>): Result<Record<string, unknown>, string> {
  const zoned = { ...rule, recurrence_timezone: zone }
  if (from === null) return ok(zoned)
  return due === undefined
    ? err('시작 날짜 뒤에 실행할 시각을 찾지 못했습니다. 규칙을 확인하세요.')
    : ok({ ...zoned, due_at_iso: due })
}

/** A schedule's time while a person sets it. */
export interface WhenEdit {
  /** What the server has. Null for a schedule that is being made. */
  readonly stored: WhenDraft | null
  /** The next run the server has. The tools take a first run beside a rule, so it need not be one the rule names. */
  readonly due: number | null
  readonly draft: WhenDraft
  /** The stored expiry in Unix seconds. The server drops it when a new time does not come with it. */
  readonly expiry: number | null
}

export function newWhenEdit(now: number): WhenEdit {
  return { stored: null, due: null, draft: newWhen(now), expiry: null }
}

/** Null when the row's rule, or the one time it runs, did not read: such a time is left alone. */
export function storedWhenEdit(
  row: Pick<ScheduleRow, 'repeat' | 'nextDueAt' | 'dueAt' | 'expiresAt' | 'expiresAtUnix'>, now: number,
): WhenEdit | null {
  const stored = storedWhen(row, now)
  const expiry = row.expiresAtUnix ?? (row.expiresAt === null ? null : Date.parse(row.expiresAt) / 1000)
  return stored === null ? null : { stored, due: readInstantMs(row.nextDueAt ?? row.dueAt), draft: stored, expiry }
}

/** What a time says, whatever order its hours were set in. */
function said(when: When): string {
  return JSON.stringify(when.kind === 'weekly' ? { ...when, hours: hoursInOrder(when.hours) } : when)
}

/** Whether it is what the server already has. */
function isAsStored({ stored, draft }: WhenEdit): boolean {
  return stored !== null && said(chosenWhen(draft)) === said(chosenWhen(stored))
}

/** The next runs after `now` once it is saved, or null for a rule that does not read. */
export function editRuns(edit: WhenEdit, now: number, count: number): readonly number[] | null {
  const when = chosenWhen(edit.draft)
  const { due } = edit
  if (due === null || due <= now || !isAsStored(edit)) return nextRuns(when, now, count)
  return [due, ...(nextRuns(when, due, count - 1) ?? [])]
}

/** The arguments to save it with: none while it is what the server already has, which leaves the next run alone. */
export function whenEditArguments(edit: WhenEdit, now: number): Result<Record<string, unknown>, string> {
  if (isAsStored(edit)) return ok({})
  const timing = whenArguments(chosenWhen(edit.draft), now)
  return timing.ok && edit.expiry !== null ? ok({ ...timing.value, expires_at_unix: edit.expiry }) : timing
}
