/** Synchronous wire observations used during initial store normalization.
 * Keep these readers independent of feature schema runtimes. */
function isCandleAccountRevision(value: unknown): value is string {
  return typeof value === 'string' && value.length === 64 && /^[0-9a-f]{64}$/.test(value)
}

export function readCandleAccountRevision(value: unknown): string | null | undefined {
  return value === null ? null : isCandleAccountRevision(value) ? value : undefined
}
