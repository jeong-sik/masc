/**
 * The days and times a rule names on a calendar.
 *
 * A cron rule is read as `Schedule_domain` reads it: five fields of numbers, 7 for Sunday as well as 0,
 * and a day that must match both the date and the week day when one of the two starts with `*`,
 * or either when neither does.
 */
import { MS_PER_DAY, SECONDS_PER_MINUTE } from '../../lib/format-time'
import { firstInstant, wallTime, type CalendarZone } from './schedule-zone'

/** The days of a week by cron's numbers, in the order a week is read here. */
export const WEEK_DAYS = [1, 2, 3, 4, 5, 6, 0] as const
export type WeekDay = (typeof WEEK_DAYS)[number]
export const WORK_DAYS: readonly WeekDay[] = [1, 2, 3, 4, 5]

/** The name of a day numbered as both cron and `Date.getDay` do it. */
export function dayName(day: number): string {
  return '일월화수목금토'.charAt(day)
}

export function inWeekOrder(days: readonly number[]): readonly WeekDay[] {
  return WEEK_DAYS.filter((day) => days.includes(day))
}

export function sameDays(a: readonly WeekDay[], b: readonly WeekDay[]): boolean {
  return a.length === b.length && a.every((day) => b.includes(day))
}

export interface CalendarRule {
  readonly weekDays: readonly number[]
  /** Null where any date will do. `either` runs on a day that matches the date or the week day alone. */
  readonly date: { readonly dates: readonly number[]; readonly months: readonly number[]; readonly either: boolean } | null
  /** Seconds of the day, from the first. */
  readonly times: readonly number[]
}

/** The numbers one cron field names, or null when the server would refuse it. */
export function cronNumbers(field: string, min: number, max: number): readonly number[] | null {
  const numbers = new Set<number>()
  for (const part of field.split(',')) {
    const match = /^(\*|(\d+)(?:-(\d+))?)(?:\/(\d+))?$/.exec(part)
    if (match === null) return null
    const [, base, low, high, by] = match
    if (by !== undefined && base !== '*' && high === undefined) return null
    const from = base === '*' ? min : Number(low)
    const to = base === '*' ? max : Number(high ?? low)
    const step = by === undefined ? 1 : Number(by)
    if (step < 1 || from > to || from < min || to > max) return null
    for (let n = from; n <= to; n += step) numbers.add(n)
  }
  return [...numbers].sort((a, b) => a - b)
}

/** The five fields of a cron rule, or null for any other number of them. */
export function cronFields(expression: string): readonly [string, string, string, string, string] | null {
  const [minute, hour, date, month, day, ...more] = expression.trim().split(/ +/)
  return minute === undefined || hour === undefined || date === undefined || month === undefined || day === undefined
    || more.length > 0 ? null : [minute, hour, date, month, day]
}

/** The week days a cron field names, or null when the server would refuse it. */
export function cronWeekDays(field: string): readonly WeekDay[] | null {
  const days = cronNumbers(field, 0, 7)
  return days === null ? null : inWeekOrder(days.map((n) => (n === 7 ? 0 : n)))
}

/** A cron rule, or null when the server would refuse to read it. */
export function readCron(expression: string): CalendarRule | null {
  const fields = cronFields(expression)
  if (fields === null) return null
  const minutes = cronNumbers(fields[0], 0, 59)
  const hours = cronNumbers(fields[1], 0, 23)
  const dates = cronNumbers(fields[2], 1, 31)
  const months = cronNumbers(fields[3], 1, 12)
  const weekDays = cronWeekDays(fields[4])
  if (minutes === null || hours === null || dates === null || months === null || weekDays === null) return null
  return {
    weekDays,
    date: { dates, months, either: !fields[2].startsWith('*') && !fields[4].startsWith('*') },
    times: hours.flatMap((hour) => minutes.map((minute) => (hour * 60 + minute) * SECONDS_PER_MINUTE)),
  }
}

const LONGEST_MONTHS = [31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31] as const

/** Whether some day will match. Every date that exists falls on every week day in the end. */
export function hasDay({ weekDays, date }: CalendarRule): boolean {
  return weekDays.length > 0 && (date === null || date.either
    || date.months.some((month) => date.dates.some((day) => day <= (LONGEST_MONTHS[month - 1] ?? 0))))
}

function isOn({ weekDays, date }: CalendarRule, day: Date): boolean {
  const onWeekDay = weekDays.includes(day.getUTCDay())
  if (date === null) return onWeekDay
  const onDate = date.dates.includes(day.getUTCDate())
  return date.months.includes(day.getUTCMonth() + 1) && (date.either ? onDate || onWeekDay : onDate && onWeekDay)
}

/** A saved first run can be independent of the rule, or come from a
 *  different version of the region's clock. Check both directions,
 *  including which occurrence of a repeated minute the clock picked. */
export function namesInstant(rule: CalendarRule, zone: CalendarZone, instant: number): boolean {
  const wall = wallTime(instant, zone)
  const day = Math.floor(wall / MS_PER_DAY) * MS_PER_DAY
  return isOn(rule, new Date(day)) && rule.times.includes((wall - day) / 1000)
    && firstInstant(wall, zone) === instant
}

// A date can match yet always fall in a gap, e.g. 02:00 on the second Sunday of March in New York.
// Preview a full 400-year cycle of weekdays and leap days without a run before giving up.
const GREGORIAN_CYCLE_MS = 146_097 * MS_PER_DAY

// The server accepts four-digit years for both the local date and the UTC instant.
export const LAST_DAY = '9999-12-31'
const LAST_INSTANT = Date.parse(`${LAST_DAY}T23:59:59Z`)

/** The preview starts on the chosen civil date, which may itself have no midnight or no instants at all. */
export function calendarRuns(
  rule: CalendarRule, zone: CalendarZone, after: number, count: number, from: string | null,
): readonly number[] {
  const runs: number[] = []
  if (rule.times.length === 0 || !hasDay(rule)) return runs
  const localNow = wallTime(after, zone)
  const today = Math.floor(localNow / MS_PER_DAY) * MS_PER_DAY
  const start = from === null ? today : Math.max(today, Date.parse(`${from}T00:00:00Z`))
  let last = start + GREGORIAN_CYCLE_MS
  for (let day = start; day <= last && day <= LAST_INSTANT && runs.length < count; day += MS_PER_DAY) {
    if (!isOn(rule, new Date(day))) continue
    for (const second of rule.times) {
      const wall = day + second * 1000
      if (wall <= localNow) continue
      const at = firstInstant(wall, zone)
      if (at === null || at <= after || at > LAST_INSTANT) continue
      runs.push(at)
      if (runs.length === count) return runs
      last = day + GREGORIAN_CYCLE_MS
    }
  }
  return runs
}
