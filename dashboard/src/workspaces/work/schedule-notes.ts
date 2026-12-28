import type { ApiError } from '../../core/transport'
import { unixSecondsToDate } from '../../lib/format-time'
import { isCount, isNonBlank, isRecord } from '../../lib/type-guards'
import { parseActorKind, type ScheduleActorKind } from './schedule-observation'

interface ScheduleNote {
  readonly id: string
  readonly author: string
  readonly kind: ScheduleActorKind
  readonly createdAt: string
  /** A blank string still occupies a position in the append-only log. */
  readonly body: string | null
}

export interface ScheduleNotesPage {
  readonly notes: readonly ScheduleNote[]
  readonly total: number
  readonly older: string | null
}

function readNote(value: unknown, scheduleId: string): ScheduleNote | null {
  if (!isRecord(value) || value.schedule_id !== scheduleId || !isNonBlank(value.note_id)
    || !isNonBlank(value.author_id) || typeof value.body !== 'string' || typeof value.created_at !== 'number') return null
  const kind = parseActorKind(value.author_kind)
  const created = unixSecondsToDate(value.created_at)
  if (!kind || !Number.isFinite(created.getTime())) return null
  return {
    id: value.note_id, author: value.author_id, kind,
    createdAt: created.toISOString(), body: isNonBlank(value.body) ? value.body : null,
  }
}

// The server may shorten a page to fit the result. Its cursor is the id of
// the oldest returned note, excluded from the next page.
export function readNotesPage(value: unknown, scheduleId: string, before: string | null): ScheduleNotesPage | null {
  if (!isRecord(value) || value.status !== 'ok' || value.schedule_id !== scheduleId
    || !isCount(value.total_count) || !isCount(value.limit) || value.limit === 0
    || typeof value.has_more_older !== 'boolean' || !Array.isArray(value.notes)
    || value.notes.length > value.limit) return null
  const notes: ScheduleNote[] = []
  const ids = new Set<string>()
  for (const raw of value.notes) {
    const note = readNote(raw, scheduleId)
    if (!note || note.id === before || ids.has(note.id)) return null
    ids.add(note.id)
    notes.push(note)
  }
  const total = value.total_count
  const older = value.next_before_note_id
  if (value.has_more_older) {
    if (!isNonBlank(older) || older !== notes[0]?.id) return null
  } else if (older !== null) return null
  if ((total === 0) !== (notes.length === 0)) return null
  if (total < notes.length + Number(before !== null) + Number(value.has_more_older)) return null
  if (before === null && !value.has_more_older && total !== notes.length) return null
  return { notes: notes.reverse(), total, older }
}

export function confirmsScheduleNote(value: unknown, scheduleId: string, body: string): boolean {
  return isRecord(value) && value.status === 'ok' && isCount(value.note_count)
    && value.note_count > 0 && readNote(value.note, scheduleId)?.body === body
}

// handle_note_add returns policy and workflow refusals before any append.
// A store error can leave the result unknown, even with an MCP error reply.
export function refusedScheduleNote(error: ApiError): boolean {
  if (error.kind === 'forbidden' || error.kind === 'unauthorized' || error.kind === 'csrf_rejected') return true
  const result = error.body
  if (error.kind !== 'validation' || error.code !== 'tool_rejected' || !isRecord(result)) return false
  const facts = result.structuredContent
  if (isRecord(facts) && Object.hasOwn(facts, 'effect_disposition')) {
    return facts.effect_disposition === 'proven_pre_effect'
  }
  if (!isRecord(result._meta)) return false
  const call = result._meta['com.github.yousleepwhen.masc/call']
  return isRecord(call) && call.tool === 'masc_schedule_note_add'
    && (call.failure_class === 'policy_rejection' || call.failure_class === 'workflow_rejection')
}
