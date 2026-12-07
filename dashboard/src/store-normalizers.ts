import { isRecord, asString, asStringArray } from './components/common/normalize'
import type { Task } from './types'

export type StoredHandoff =
  | { kind: 'absent' }
  | { kind: 'readable'; context: NonNullable<Task['handoff_context']> }
  | { kind: 'unreadable' }

const HANDOFF_OPTIONAL_STRING_KEYS = ['reason', 'next_step', 'failure_mode', 'updated_at', 'updated_by'] as const

function isOptionalWireString(value: unknown): boolean {
  return value === undefined || value === null || typeof value === 'string'
}

// The server writes a stored handoff it cannot decode back unchanged (#38219),
// so a value that breaks the handoff wire contract is a stored-but-unreadable
// note, not a note with empty fields. The checks follow the server decoder:
// an absent key takes its default, a present key must have its declared type.
export function parseStoredHandoff(value: unknown): StoredHandoff {
  if (value === undefined || value === null) return { kind: 'absent' }
  if (!isRecord(value)) return { kind: 'unreadable' }
  const summary = value.summary
  if (summary !== undefined && typeof summary !== 'string') return { kind: 'unreadable' }
  if (!HANDOFF_OPTIONAL_STRING_KEYS.every(key => isOptionalWireString(value[key]))) {
    return { kind: 'unreadable' }
  }
  const refs = value.evidence_refs
  if (refs !== undefined && !(Array.isArray(refs) && refs.every(ref => typeof ref === 'string'))) {
    return { kind: 'unreadable' }
  }
  return {
    kind: 'readable',
    context: {
      summary: asString(summary, ''),
      reason: asString(value.reason) ?? null,
      next_step: asString(value.next_step) ?? null,
      failure_mode: asString(value.failure_mode) ?? null,
      evidence_refs: asStringArray(refs),
      updated_at: asString(value.updated_at) ?? null,
      updated_by: asString(value.updated_by) ?? null,
    },
  }
}
