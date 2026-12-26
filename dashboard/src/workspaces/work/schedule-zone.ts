/** The clock a calendar rule keeps. A region and a fixed offset can agree today and differ tomorrow. */
import { Temporal } from 'temporal-polyfill'
import { SECONDS_PER_MINUTE } from '../../lib/format-time'

export const MINUTE_MS = SECONDS_PER_MINUTE * 1000

export function twoDigits(n: number): string {
  return String(n).padStart(2, '0')
}

function offsetName(minutes: number): string {
  const size = Math.abs(minutes)
  return `${minutes < 0 ? '-' : '+'}${twoDigits(Math.floor(size / 60))}:${twoDigits(size % 60)}`
}

export type CalendarZone =
  | { readonly kind: 'fixed'; readonly minutes: number }
  | { readonly kind: 'region'; readonly name: string }

/** Only the spellings with a constant offset. Even Asia/Seoul has had summer time. */
function fixedMinutes(zone: string): number | null {
  const name = zone.trim()
  if (name === 'UTC' || name === 'Etc/UTC' || name === 'Z') return 0
  if (name === 'KST') return 9 * 60
  const match = /^(?:UTC)?([+-])([01]\d|2[0-3]):([0-5]\d)$/.exec(name)
  if (match === null) return null
  return (match[1] === '-' ? -1 : 1) * (Number(match[2]) * 60 + Number(match[3]))
}

const regions = new Set(Intl.supportedValuesOf('timeZone').filter((name) => name.includes('/')))

export function calendarZone(zone: string): CalendarZone | null {
  const minutes = fixedMinutes(zone)
  if (minutes !== null) return { kind: 'fixed', minutes }
  const name = zone.trim()
  if (!name.includes('/')) return null
  // A saved rule can name a link such as US/Eastern, absent from the primary identifiers.
  if (!regions.has(name)) {
    try {
      new Intl.DateTimeFormat('en', { timeZone: name })
    } catch (error) {
      if (error instanceof RangeError) return null
      throw error
    }
  }
  return { kind: 'region', name }
}

export function sameClock(zone: string, here: string): boolean {
  if (zone === here) return true
  const minutes = fixedMinutes(zone)
  return minutes !== null && minutes === fixedMinutes(here)
}

export function hereZone(): string {
  const name = new Intl.DateTimeFormat().resolvedOptions().timeZone
  return calendarZone(name) === null ? offsetName(-new Date().getTimezoneOffset()) : name
}

// Offsets off the whole hour that some place keeps.
const PART_HOUR_OFFSETS = [-570, -210, -150, 210, 270, 330, 345, 390, 525, 570, 630, 765, 825]
const WHOLE_HOUR_OFFSETS = Array.from({ length: 27 }, (_, i) => (i - 12) * 60)

const offsets = [...WHOLE_HOUR_OFFSETS, ...PART_HOUR_OFFSETS].sort((a, b) => a - b).map(offsetName)

/** Preserve the spelling already stored, including an alias the browser does not list. */
export function zoneChoices(...zones: readonly string[]): readonly string[] {
  return [...new Set([...zones, hereZone(), 'UTC', ...offsets, ...regions])]
}

/** Local calendar fields encoded as UTC milliseconds, so adding one day steps the calendar. */
export function wallTime(at: number, zone: CalendarZone): number {
  if (zone.kind === 'fixed') return at + zone.minutes * MINUTE_MS
  const zoned = Temporal.Instant.fromEpochMilliseconds(Math.floor(at)).toZonedDateTimeISO(zone.name)
  return at + zoned.offsetNanoseconds / 1_000_000
}

/** A repeated time has one run, at its earlier instant. A gap shifts the clock back under
 * `earlier`, so the reverse conversion must still name the requested wall time. */
export function firstInstant(wall: number, zone: CalendarZone): number | null {
  if (zone.kind === 'fixed') return wall - zone.minutes * MINUTE_MS
  const date = new Date(wall)
  const requested = new Temporal.PlainDateTime(
    date.getUTCFullYear(), date.getUTCMonth() + 1, date.getUTCDate(),
    date.getUTCHours(), date.getUTCMinutes(), date.getUTCSeconds(),
  )
  const chosen = requested.toZonedDateTime(zone.name, { disambiguation: 'earlier' })
  return chosen.toPlainDateTime().equals(requested) ? chosen.epochMilliseconds : null
}

export function zoneDay(at: number, zone: CalendarZone): string {
  return new Date(wallTime(at, zone)).toISOString().slice(0, 10)
}

/** The day of an instant on this browser's calendar. */
export function hereDay(at: number): string {
  return zoneDay(at, { kind: 'fixed', minutes: -new Date(at).getTimezoneOffset() })
}
