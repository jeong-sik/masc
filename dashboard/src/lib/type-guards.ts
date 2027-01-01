// Low-level type guards shared across all layers (api/, lib/, schemas/, components/).

/** Check if a value is a plain object (not null, not array). */
export function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

/** Zero or a whole number above it, small enough to be exact. */
export function isCount(value: unknown): value is number {
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= 0
}

/** An array whose every element is a string. */
export function isStringArray(value: unknown): value is ReadonlyArray<string> {
  return Array.isArray(value) && value.every(item => typeof item === 'string')
}

/** Text with something other than space in it. */
export function isNonBlank(value: unknown): value is string {
  return typeof value === 'string' && value.trim() !== ''
}

/** Keeper journals and approval registries compare IDs byte for byte.
 *  Match Server_json_object_body.nonblank_field (OCaml String.trim).
 *  Other characters, including U+00A0, belong to the ID. */
export function isKeeperRequestId(value: unknown): value is string {
  return typeof value === 'string' && /[^ \t\n\f\r]/.test(value)
}
