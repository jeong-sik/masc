import { apiMutate, type ApiError } from '../../core/transport'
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

const noteTool = 'masc_schedule_note_add'

// The schedule HTTP routes resolve the person writing in the dashboard.
// A named MCP caller leaves an agent record even for the same account.
export function addScheduleNote(input: {
  readonly schedule_id: string
  readonly expected_schedule_instance_id: string
  readonly submission_id: string
  readonly body: string
}) {
  return apiMutate<unknown>('POST', '/api/v1/tools/' + noteTool, input)
}

function noteResult(reply: unknown, ok: boolean) {
  if (!isRecord(reply) || reply.ok !== ok || !isRecord(reply.result)) return null
  return reply.result.tool_name === noteTool ? reply.result : null
}

export function confirmsScheduleNote(value: unknown, scheduleId: string, body: string): boolean {
  const result = noteResult(value, true)
  if (result?.disposition !== 'completed' || !isRecord(result.data)) return false
  const data = result.data
  return data.status === 'ok' && isCount(data.note_count)
    && data.note_count > 0 && readNote(data.note, scheduleId)?.body === body
}

// The same HTTP status can describe either a refusal or an uncertain append.
export function refusedScheduleNote(error: ApiError): boolean {
  if (error.kind === 'forbidden' || error.kind === 'unauthorized' || error.kind === 'csrf_rejected') return true
  if (error.kind !== 'validation' || error.status !== 400) return false
  const result = noteResult(error.body, false)
  return result?.disposition === 'failed' && result.effect_disposition === 'proven_pre_effect'
}
