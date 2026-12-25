/** The zones a repeat can be kept in: a fixed distance from UTC, by the names and forms the server takes. */
import { SECONDS_PER_MINUTE } from '../../lib/format-time'

export const MINUTE_MS = SECONDS_PER_MINUTE * 1000

export function twoDigits(n: number): string {
  return String(n).padStart(2, '0')
}

function offsetName(minutes: number): string {
  const size = Math.abs(minutes)
  return `${minutes < 0 ? '-' : '+'}${twoDigits(Math.floor(size / 60))}:${twoDigits(size % 60)}`
}

/** Minutes this browser's clock is ahead of UTC. */
export function hereOffset(): number {
  return -new Date().getTimezoneOffset()
}

/** Minutes a zone is ahead of UTC, as `Schedule_domain.timezone_offset_seconds` reads its name. Null for a name it refuses. */
export function zoneOffset(zone: string): number | null {
  const name = zone.trim()
  if (name === 'UTC' || name === 'Etc/UTC' || name === 'Z') return 0
  if (name === 'Asia/Seoul' || name === 'KST') return 9 * 60
  const match = /^(?:UTC)?([+-])([01]\d|2[0-3]):([0-5]\d)$/.exec(name)
  if (match === null) return null
  return (match[1] === '-' ? -1 : 1) * (Number(match[2]) * 60 + Number(match[3]))
}

/** This browser's zone by its name where the server knows that name, and by its offset elsewhere. */
export function hereZone(): string {
  const name = new Intl.DateTimeFormat().resolvedOptions().timeZone
  return zoneOffset(name) === null ? offsetName(hereOffset()) : name
}

// Offsets off the whole hour that some place keeps.
const PART_HOUR_OFFSETS = [-570, -210, -150, 210, 270, 330, 345, 390, 525, 570, 630, 765, 825]
const WHOLE_HOUR_OFFSETS = Array.from({ length: 27 }, (_, i) => (i - 12) * 60)

/** The zones to choose from: the ones named, this browser's and UTC by name, and every other offset by size. */
export function zoneChoices(...zones: readonly string[]): readonly string[] {
  const named = [...new Set([...zones, hereZone(), 'UTC'])]
  const taken = named.map(zoneOffset)
  const others = [...WHOLE_HOUR_OFFSETS, ...PART_HOUR_OFFSETS].filter((offset) => !taken.includes(offset))
  return [...named, ...others.sort((a, b) => a - b).map(offsetName)]
}

/** The day of an instant on the calendar of a zone, as a date field holds it: `2027-01-04`. */
export function zoneDay(at: number, offset: number): string {
  return new Date(at + offset * MINUTE_MS).toISOString().slice(0, 10)
}

/** The day of an instant on this browser's calendar. */
export function hereDay(at: number): string {
  return zoneDay(at, -new Date(at).getTimezoneOffset())
}
