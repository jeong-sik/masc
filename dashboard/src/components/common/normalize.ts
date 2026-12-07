// Shared type-safe normalization utilities for unknown API/SSE payloads.
// Generic coercion helpers live in `lib/json-coerce.ts` so that lib-layer
// modules can reuse them without importing upward into `components/`.

import { isRecord, hasNonEmptyStringField } from '../../lib/type-guards'
import { unixSecondsToDate } from '../../lib/format-time'
export {
  asString,
  asNumber,
  asBoolean,
  asInt,
  asStringArray,
  asRecordArray,
  asNullableString,
  asRecord,
  asStringList,
  extractArray,
} from '../../lib/json-coerce'
export { isRecord, hasNonEmptyStringField }

export function toIsoTimestamp(value: unknown): string | undefined {
  if (typeof value === 'string' && value.trim() !== '') return value
  if (typeof value !== 'number' || !Number.isFinite(value) || value <= 0) return undefined
  return unixSecondsToDate(value).toISOString()
}
