/**
 * A configured number read in the unit the server names: 300 seconds reads
 * 「5분」, 1073741824 bytes reads 「1 GiB」. Nothing here reads a key name; a
 * number without a unit stays the number the file holds.
 */

import type { ConfigNumberUnit } from '../../api/config-schema'

export const SECONDS_PER_MINUTE = 60
export const SECONDS_PER_HOUR = 3600
export const SECONDS_PER_DAY = 86_400
const BYTES_PER_KIBIBYTE = 1024
const SECOND_WORD = '초'
const MINUTE_WORD = '분'
const HOUR_WORD = '시간'
const DAY_WORD = '일'
const BINARY_PREFIXES = ['B', 'KiB', 'MiB', 'GiB', 'TiB'] as const
// Below 1 a fraction keeps this many significant digits, so a non-zero value
// never reads as 0: 0.0004 stays 0.0004.
const SMALL_SIGNIFICANT_DIGITS = 3
// From 1 up a fraction keeps this many decimals: 12345.6 reads 12,345.6.
const FRACTION_DIGITS = 2

function rounding(value: number): Intl.NumberFormatOptions {
  return Math.abs(value) < 1
    ? { maximumSignificantDigits: SMALL_SIGNIFICANT_DIGITS }
    : { maximumFractionDigits: FRACTION_DIGITS }
}

function readable(value: number): string {
  if (Number.isInteger(value)) return value.toLocaleString('ko-KR')
  return value.toLocaleString('ko-KR', rounding(value))
}

/** The number `readable` shows, rounded by the same formatter. A reading
 *  picks its unit from this, so 59.999 seconds, which reads 60, carries into
 *  「1분」 instead of reading 「60초」. */
function shownValue(value: number): number {
  if (Number.isInteger(value)) return value
  return Number(value.toLocaleString('en-US', { ...rounding(value), useGrouping: false }))
}

/** The two largest non-zero parts of a duration: 「1시간 30분」. A smaller
 *  part left out makes it 「약」. */
export function formatSeconds(seconds: number): string {
  const shown = shownValue(seconds)
  if (shown < SECONDS_PER_MINUTE) return `${readable(shown)}${SECOND_WORD}`
  const parts: [number, string][] = [
    [Math.floor(shown / SECONDS_PER_DAY), DAY_WORD],
    [Math.floor((shown % SECONDS_PER_DAY) / SECONDS_PER_HOUR), HOUR_WORD],
    [Math.floor((shown % SECONDS_PER_HOUR) / SECONDS_PER_MINUTE), MINUTE_WORD],
    [shown % SECONDS_PER_MINUTE, SECOND_WORD],
  ]
  const first = parts.findIndex(([amount]) => amount > 0)
  const kept = parts.slice(first, first + 2).filter(([amount]) => amount > 0)
  const dropped = parts.slice(first + 2).some(([amount]) => amount > 0)
  const text = kept.map(([amount, label]) => `${readable(amount)}${label}`).join(' ')
  return dropped ? `약 ${text}` : text
}

export function formatBytes(bytes: number): string {
  let value = bytes
  let prefix = 0
  // 1048575 bytes is 1023.999 KiB, which reads 1024, so it carries to MiB.
  while (shownValue(value) >= BYTES_PER_KIBIBYTE && prefix < BINARY_PREFIXES.length - 1) {
    value /= BYTES_PER_KIBIBYTE
    prefix += 1
  }
  return `${readable(value)} ${BINARY_PREFIXES[prefix]}`
}

/** The number as a person reads it in its unit. A plain number (a port) or
 *  one without a unit reads exactly as the file holds it. */
export function formatNumberInUnit(value: number, unit: ConfigNumberUnit | null): string {
  switch (unit) {
    case 'seconds':
    case 'seconds_between':
      return formatSeconds(value)
    case 'days': return `${readable(value)}${DAY_WORD}`
    case 'bytes': return formatBytes(value)
    case 'kibibytes': return formatBytes(value * BYTES_PER_KIBIBYTE)
    case 'tokens': return `${readable(value)} 토큰`
    case 'pixels': return `${readable(value)}px`
    case 'per_second': return `초당 ${readable(value)}`
    case 'multiple': return `${readable(value)}배`
    case 'percent': return `${readable(value)}%`
    case 'count': return readable(value)
    case 'plain':
    case null:
      return String(value)
  }
}

/** The word an input box's number is counted in. Count and plain numbers
 *  need none. */
export function unitWord(unit: ConfigNumberUnit): string | null {
  switch (unit) {
    case 'seconds':
    case 'seconds_between':
      return SECOND_WORD
    case 'days': return DAY_WORD
    case 'bytes': return '바이트'
    case 'kibibytes': return 'KiB'
    case 'tokens': return '토큰'
    case 'pixels': return 'px'
    case 'per_second': return '/초'
    case 'multiple': return '배'
    case 'percent': return '%'
    case 'count':
    case 'plain':
      return null
  }
}

/** A unit a number box can count in, and how many of the field's own unit
 *  one of it holds: a MiB holds 1,048,576 bytes. */
export interface UnitScale {
  readonly label: string
  readonly factor: number
}
export type UnitScales = readonly [UnitScale, ...UnitScale[]]

const BYTE_SCALES: UnitScales = [
  { label: BINARY_PREFIXES[0], factor: 1 },
  ...BINARY_PREFIXES.slice(1).map((label, index) => ({ label, factor: BYTES_PER_KIBIBYTE ** (index + 1) })),
]
const KIBIBYTE_SCALES: UnitScales = [
  { label: BINARY_PREFIXES[1], factor: 1 },
  ...BYTE_SCALES.slice(2).map(({ label, factor }) => ({ label, factor: factor / BYTES_PER_KIBIBYTE })),
]
const SECOND_SCALES: UnitScales = [
  { label: SECOND_WORD, factor: 1 },
  { label: MINUTE_WORD, factor: SECONDS_PER_MINUTE },
  { label: HOUR_WORD, factor: SECONDS_PER_HOUR },
  { label: DAY_WORD, factor: SECONDS_PER_DAY },
]

/** The units a box may count a number in, smallest first. A unit with no
 *  larger one worth picking has none, and its box counts in the unit itself. */
export function scalesOf(unit: ConfigNumberUnit): UnitScales | null {
  switch (unit) {
    case 'bytes': return BYTE_SCALES
    case 'kibibytes': return KIBIBYTE_SCALES
    case 'seconds':
    case 'seconds_between':
      return SECOND_SCALES
    case 'days':
    case 'tokens':
    case 'pixels':
    case 'per_second':
    case 'multiple':
    case 'percent':
    case 'count':
    case 'plain':
      return null
  }
}

// Binary floating point leaves a tail when it multiplies or divides by a unit
// size: 1.1 × 3600 = 3960.0000000000005. A result this close to a whole
// number for its size is that number, and any other drops the tail at this
// many significant digits. A whole result is never rounded, so a 16-digit
// byte count stays exact.
const WHOLE_TOLERANCE = 8 * Number.EPSILON
const SCALE_PRECISION = 15

function withoutTail(value: number): number {
  const whole = Math.round(value)
  if (Math.abs(value - whole) <= Math.abs(value) * WHOLE_TOLERANCE) return whole
  return Number(value.toPrecision(SCALE_PRECISION))
}

/** The number a box shows for a stored value in a scale. */
export function inScale(value: number, scale: UnitScale): number {
  return withoutTail(value / scale.factor)
}

/** The number the file stores for a number typed in a scale. */
export function fromScale(typed: number, scale: UnitScale): number {
  return withoutTail(typed * scale.factor)
}

/** The largest scale a value reads in as 1 or more with as many decimals as a
 *  reading shows: 268,435,456 bytes read 256 MiB, 90초 reads 1.5분, and 100초
 *  stays 100초. A box with no number starts in the smallest scale. */
export function fittingScale(value: number | null, scales: UnitScales): UnitScale {
  if (value === null) return scales[0]
  const fitting = [...scales].reverse().find((scale) => {
    const shown = Number((value / scale.factor).toFixed(FRACTION_DIGITS))
    return Math.abs(shown) >= 1 && fromScale(shown, scale) === value
  })
  return fitting ?? scales[0]
}

/** Whether a value counted in a box's smallest unit reads in a larger one:
 *  1,000,000 bytes read 976.56 KiB. It reads as rounded, so 59.999초 reads
 *  1분. */
export function readsLarger(value: number, scales: UnitScales): boolean {
  const larger = scales[1]
  return larger !== undefined && Math.abs(shownValue(value)) >= larger.factor
}
