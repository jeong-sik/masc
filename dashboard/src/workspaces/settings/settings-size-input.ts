/**
 * A size the settings file holds as text, `2g` or `256m`, counted as a number so it takes the number box with units.
 * Docker and the microVM read the letter as a binary unit, so `m` is MiB.
 */

import type { UnitScales } from './settings-number-format'

const KIBIBYTES_PER_MEBIBYTE = 1024
const MEBIBYTES_PER_GIBIBYTE = 1024

/** The units a size is picked in, counted in KiB. */
export const SIZE_SCALES: UnitScales = [
  { label: 'MiB', factor: KIBIBYTES_PER_MEBIBYTE },
  { label: 'GiB', factor: KIBIBYTES_PER_MEBIBYTE * MEBIBYTES_PER_GIBIBYTE },
]

export const SIZE_ERROR = 'MiB로 셀 때 1 이상의 정수가 되게 입력하세요.'

/** The KiB a size text holds, or null when it is written in another form, which the plain box shows as it is. */
export function sizeInKibibytes(value: unknown): number | null {
  const [, amount, letter] = typeof value === 'string' ? /^(\d+)([mg])$/i.exec(value.trim()) ?? [] : []
  if (amount === undefined || letter === undefined) return null
  const mebibytes = Number(amount) * (letter.toLowerCase() === 'g' ? MEBIBYTES_PER_GIBIBYTE : 1)
  return mebibytes * KIBIBYTES_PER_MEBIBYTE
}

/** The size as the file writes it, in the larger letter it is whole in; null when it is no whole MiB. */
export function sizeText(kibibytes: number): string | null {
  const mebibytes = kibibytes / KIBIBYTES_PER_MEBIBYTE
  if (!Number.isSafeInteger(mebibytes) || mebibytes < 1) return null
  return mebibytes % MEBIBYTES_PER_GIBIBYTE === 0 ? `${mebibytes / MEBIBYTES_PER_GIBIBYTE}g` : `${mebibytes}m`
}
