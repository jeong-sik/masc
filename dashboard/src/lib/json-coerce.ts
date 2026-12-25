// Shared coercion helpers for modules below the component layer.

import { isCount, isNonBlank, isRecord } from './type-guards'

export function asString(value: unknown): string | undefined
export function asString(value: unknown, fallback: string): string
export function asString(value: unknown, fallback?: string): string | undefined {
  if (typeof value === 'string') {
    if (fallback === undefined) {
      const trimmed = value.trim()
      return trimmed !== '' ? trimmed : undefined
    }
    return value
  }
  return fallback ?? undefined
}

export function asNumber(value: unknown): number | undefined
export function asNumber(value: unknown, fallback: number): number
export function asNumber(value: unknown, fallback?: number): number | undefined {
  return typeof value === 'number' && Number.isFinite(value) ? value : (fallback ?? undefined)
}

export function asBoolean(value: unknown): boolean | undefined
export function asBoolean(value: unknown, fallback: boolean): boolean
export function asBoolean(value: unknown, fallback?: boolean): boolean | undefined {
  return typeof value === 'boolean' ? value : (fallback ?? undefined)
}

export function asInt(value: unknown): number | undefined {
  if (typeof value === 'number' && Number.isFinite(value)) return Math.trunc(value)
  if (typeof value !== 'string') return undefined
  const parsed = Number.parseInt(value.trim(), 10)
  return Number.isFinite(parsed) ? parsed : undefined
}

export function asStringArray(value: unknown): string[] {
  if (!Array.isArray(value)) return []
  return value
    .map(item => (typeof item === 'string' ? item.trim() : ''))
    .filter(Boolean)
}

/** The texts of an array as they were written, without the blank ones. */
export function asNonBlankStrings(value: unknown): string[] {
  return Array.isArray(value) ? value.filter(isNonBlank) : []
}

export function asRecordArray(value: unknown): Record<string, unknown>[] {
  if (!Array.isArray(value)) return []
  return value.filter(isRecord)
}

/** Text without the space around it, or `null` when nothing is left. */
export function asNonEmptyString(value: unknown): string | null {
  return asString(value) ?? null
}

export function asFiniteNumber(value: unknown): number | null {
  return typeof value === 'number' && Number.isFinite(value) ? value : null
}

export function asSafeInt(value: unknown): number | null {
  return typeof value === 'number' && Number.isSafeInteger(value) ? value : null
}

/** A count of things: zero or a whole number above it. */
export function asCount(value: unknown): number | null {
  return isCount(value) ? value : null
}

export function asRecord(value: unknown): Record<string, unknown> | null {
  return isRecord(value) ? value : null
}

/** The value a JSON text holds, or `null` when it is blank or not JSON. */
export function parseJsonOrNull(raw: string | null | undefined): unknown {
  if (!isNonBlank(raw)) return null
  try {
    return JSON.parse(raw) as unknown
  } catch {
    return null
  }
}
