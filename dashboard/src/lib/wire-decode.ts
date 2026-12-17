/**
 * Strict wire-boundary helpers that distinguish omitted optional fields
 * (`undefined`) from malformed non-array / non-record payloads (`"oops"`,
 * `{}`, `123`, `null`, etc.) so schema drift surfaces as an explicit decode
 * error instead of being silently coerced to an empty collection.
 */

export function isJsonRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

export function describeWireType(value: unknown): string {
  if (value === null) return 'null'
  if (Array.isArray(value)) return 'array'
  return typeof value
}

export function expectWireRecord(raw: unknown, context: string): Record<string, unknown> {
  if (!isJsonRecord(raw)) {
    throw new Error(`${context}: JSON 객체가 필요합니다 (${describeWireType(raw)} 수신).`)
  }
  return raw
}

export function expectOptionalArrayField<T>(
  record: Record<string, unknown>,
  field: string,
  context: string,
): readonly T[] {
  const value = record[field]
  if (value === undefined) return []
  if (!Array.isArray(value)) {
    throw new Error(`${context}: "${field}" 필드는 배열이어야 합니다 (${describeWireType(value)} 수신).`)
  }
  return value as readonly T[]
}

export function expectRequiredArrayField<T>(
  record: Record<string, unknown>,
  field: string,
  context: string,
): readonly T[] {
  const value = record[field]
  if (!Array.isArray(value)) {
    throw new Error(`${context}: "${field}" 필드는 필수 배열입니다 (${describeWireType(value)} 수신).`)
  }
  return value as readonly T[]
}

export function expectOptionalRecordField(
  record: Record<string, unknown>,
  field: string,
  context: string,
): Record<string, unknown> {
  const value = record[field]
  if (value === undefined) return {}
  if (!isJsonRecord(value)) {
    throw new Error(`${context}: "${field}" 필드는 객체여야 합니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

export function expectRequiredRecordField(
  record: Record<string, unknown>,
  field: string,
  context: string,
): Record<string, unknown> {
  const value = record[field]
  if (!isJsonRecord(value)) {
    throw new Error(`${context}: "${field}" 필드는 필수 객체입니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

export function expectRequiredStringField(
  record: Record<string, unknown>,
  field: string,
  context: string,
): string {
  const value = record[field]
  if (typeof value !== 'string') {
    throw new Error(`${context}: "${field}" 필드는 필수 문자열입니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

export function expectRequiredNumberField(
  record: Record<string, unknown>,
  field: string,
  context: string,
): number {
  const value = record[field]
  if (typeof value !== 'number' || !Number.isFinite(value)) {
    throw new Error(`${context}: "${field}" 필드는 필수 숫자입니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

/** Text, or the `null` the server sends in its place. An omitted field is an error. */
export function expectNullableStringField(
  record: Record<string, unknown>,
  field: string,
  context: string,
): string | null {
  const value = record[field]
  if (value === null) return null
  if (typeof value !== 'string') {
    throw new Error(`${context}: "${field}" 필드는 문자열이나 null 이어야 합니다 (${describeWireType(value)} 수신).`)
  }
  return value
}

/** `null` when the field is omitted. A field that is sent must be a string. */
export function expectOptionalStringField(
  record: Record<string, unknown>,
  field: string,
  context: string,
): string | null {
  if (record[field] === undefined) return null
  return expectRequiredStringField(record, field, context)
}

/** `null` when the field is omitted. A field that is sent must be a finite number. */
export function expectOptionalNumberField(
  record: Record<string, unknown>,
  field: string,
  context: string,
): number | null {
  if (record[field] === undefined) return null
  return expectRequiredNumberField(record, field, context)
}

export function expectRecordElements<T>(
  items: readonly unknown[],
  field: string,
  context: string,
): readonly T[] {
  for (let i = 0; i < items.length; i += 1) {
    const item = items[i]
    if (!isJsonRecord(item)) {
      throw new Error(`${context}: "${field}[${i}]" 항목은 객체여야 합니다 (${describeWireType(item)} 수신).`)
    }
  }
  return items as readonly T[]
}

export function expectStringElements(
  items: readonly unknown[],
  field: string,
  context: string,
): readonly string[] {
  for (let i = 0; i < items.length; i += 1) {
    const item = items[i]
    if (typeof item !== 'string') {
      throw new Error(`${context}: "${field}[${i}]" 항목은 문자열이어야 합니다 (${describeWireType(item)} 수신).`)
    }
  }
  return items as readonly string[]
}

export function expectOptionalRecordArrayField<T>(
  record: Record<string, unknown>,
  field: string,
  context: string,
): readonly T[] {
  return expectRecordElements<T>(expectOptionalArrayField<unknown>(record, field, context), field, context)
}

export function expectOptionalStringArrayField(
  record: Record<string, unknown>,
  field: string,
  context: string,
): readonly string[] {
  return expectStringElements(expectOptionalArrayField<unknown>(record, field, context), field, context)
}

/** A code the server sent, read against the codes this build knows. */
export type CodeRead<K extends string> =
  | { readonly kind: 'known'; readonly code: K }
  /** Sent, but no code this build knows. A screen shows `raw` as it came,
   *  never a known state in its place. */
  | { readonly kind: 'unknown'; readonly raw: string }
  /** Not sent, null, or blank. */
  | { readonly kind: 'absent' }

/** A code the server did send: one this build knows, or kept as written. */
export type SentCode<K extends string> = Exclude<CodeRead<K>, { readonly kind: 'absent' }>

/** Reads `raw` as one of `known`. A value that is not text is unknown too,
 *  and keeps its JSON form as its raw text. */
export function readCode<K extends string>(raw: unknown, known: readonly K[]): CodeRead<K> {
  if (raw === undefined || raw === null) return { kind: 'absent' }
  if (typeof raw !== 'string') return { kind: 'unknown', raw: JSON.stringify(raw) }
  const text = raw.trim()
  if (text === '') return { kind: 'absent' }
  const code = known.find((candidate) => candidate === text)
  return code === undefined ? { kind: 'unknown', raw: text } : { kind: 'known', code }
}
