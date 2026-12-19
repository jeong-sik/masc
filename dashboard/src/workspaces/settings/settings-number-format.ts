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
  if (shown < SECONDS_PER_MINUTE) return `${readable(shown)}초`
  const parts: [number, string][] = [
    [Math.floor(shown / SECONDS_PER_DAY), '일'],
    [Math.floor((shown % SECONDS_PER_DAY) / SECONDS_PER_HOUR), '시간'],
    [Math.floor((shown % SECONDS_PER_HOUR) / SECONDS_PER_MINUTE), '분'],
    [shown % SECONDS_PER_MINUTE, '초'],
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
    case 'days': return `${readable(value)}일`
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
      return '초'
    case 'days': return '일'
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

/** Whether the value reads in a larger unit than the box counts in. */
export function readsLarger(value: number, unit: ConfigNumberUnit): boolean {
  switch (unit) {
    case 'seconds':
    case 'seconds_between':
      return shownValue(value) >= SECONDS_PER_MINUTE
    case 'bytes':
    case 'kibibytes':
      return shownValue(value) >= BYTES_PER_KIBIBYTE
    case 'days':
    case 'tokens':
    case 'pixels':
    case 'per_second':
    case 'multiple':
    case 'percent':
    case 'count':
    case 'plain':
      return false
  }
}
