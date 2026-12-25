/** The words for when a schedule runs and how it repeats, the same in its row and in the control that sets it. */
import { daysAhead, SECONDS_PER_DAY, SECONDS_PER_HOUR, SECONDS_PER_MINUTE } from '../../lib/format-time'
import { dayName, inWeekOrder, sameDays, WEEK_DAYS, WORK_DAYS, type WeekDay } from './schedule-calendar'
import type { ScheduleRepeat } from './schedule-observation'
import { weeklyOfCron } from './schedule-when'
import { hereOffset, twoDigits, zoneOffset } from './schedule-zone'

const AMOUNT_UNITS = [
  { seconds: SECONDS_PER_DAY, word: '일' },
  { seconds: SECONDS_PER_HOUR, word: '시간' },
  { seconds: SECONDS_PER_MINUTE, word: '분' },
  { seconds: 1, word: '초' },
] as const
export const INTERVAL_UNITS = [...AMOUNT_UNITS].reverse()

/** An interval in its largest whole unit: 1800 seconds are 30 분. */
export function intervalAmount(seconds: number): { readonly amount: number; readonly unit: (typeof AMOUNT_UNITS)[number] } {
  const unit = AMOUNT_UNITS.find((u) => seconds >= u.seconds && seconds % u.seconds === 0) ?? AMOUNT_UNITS[3]
  return { amount: seconds / unit.seconds, unit }
}

export function clockWords(hour: number, minute: number, second = 0): string {
  const clock = `${twoDigits(hour)}:${twoDigits(minute)}`
  return second === 0 ? clock : `${clock}:${twoDigits(second)}`
}

function dayWords(days: readonly WeekDay[]): string {
  if (days.length === WEEK_DAYS.length) return '매일'
  if (sameDays(days, WORK_DAYS)) return '평일'
  if (sameDays(days, [6, 0])) return '주말'
  return inWeekOrder(days).map(dayName).join('·')
}

/** How often it runs, in the words of a schedule's row. The zone is named only where its clock differs from this browser's. */
export function repeatWords(repeat: ScheduleRepeat, here = hereOffset()): string | null {
  const zoned = (words: string, zone: string) => (zoneOffset(zone) === here ? words : `${words} ${zone}`)
  switch (repeat.kind) {
    case 'one_shot':
      return null
    case 'interval': {
      const { amount, unit } = intervalAmount(repeat.seconds)
      return `${amount}${unit.word}마다`
    }
    case 'daily':
      return zoned(`매일 ${clockWords(repeat.hour, repeat.minute, repeat.second)}`, repeat.zone)
    case 'cron': {
      const weekly = weeklyOfCron({ ...repeat, from: null })
      return weekly === null
        ? zoned(`cron ${repeat.expression}`, repeat.zone)
        : zoned(`${dayWords(weekly.days)} ${weekly.hours.map((hour) => clockWords(hour, weekly.minute)).join('·')}`, repeat.zone)
    }
  }
}

const DAYS_OF_A_YEAR = 365

/** When a run comes. The year is named once the same date also comes sooner. */
export function runWords(at: number, now: number): string {
  const date = new Date(at)
  const ahead = daysAhead(at / 1000, now / 1000)
  const day = ahead === 0 ? '오늘'
    : ahead === 1 ? '내일'
    : `${ahead < DAYS_OF_A_YEAR ? '' : `${date.getFullYear()}년 `}${date.getMonth() + 1}월 ${date.getDate()}일 (${dayName(date.getDay())})`
  return `${day} ${clockWords(date.getHours(), date.getMinutes(), date.getSeconds())}`
}
