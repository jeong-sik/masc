// Shared type-safe normalization utilities for unknown API/SSE payloads.
// Generic coercion helpers live in `lib/json-coerce.ts` so that lib-layer
// modules can reuse them without importing upward into `components/`.

import { isRecord, hasNonEmptyStringField } from '../../lib/type-guards'
export {
  asString,
  asNumber,
  asBoolean,
  asInt,
  asStringArray,
  asRecordArray,
  asNullableString,
  asRecord,
} from '../../lib/json-coerce'
export { isRecord, hasNonEmptyStringField }
