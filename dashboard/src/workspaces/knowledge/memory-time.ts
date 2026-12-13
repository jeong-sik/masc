/** Keeper observations are Unix seconds. Zero is the existing missing-time
 * sentinel. Keep the fractional part of the last second of 9999. */
export function memoryInstant(seconds: number | undefined): number | null {
  return seconds !== undefined && seconds > 0 && seconds < 253_402_300_800
    ? seconds : null
}

/** Compatible with the fact tables' numeric key for missing dates. */
export function memoryDateKey(seconds: number | undefined): number {
  return memoryInstant(seconds) ?? 0
}
