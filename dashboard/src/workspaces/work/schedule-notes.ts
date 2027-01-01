import { authSession, type AuthSession } from '../../core/auth'
import { runOutboxMutation } from '../../core/mutation-outbox'
import { completedToolData } from '../../lib/completed-tool'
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
    || ('ok' in value && value.ok !== true) || ('success' in value && value.success !== true)
    || value.error != null || value.error_code != null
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
interface Submission {
  readonly schedule_id: string
  readonly expected_schedule_instance_id: string
  readonly submission_id: string
  readonly body: string
}

export function addScheduleNote(
  input: Submission,
  options?: { readonly confirmRetry?: boolean },
) {
  const author = authSession.peek()
  return runOutboxMutation<void>(
    {
      domain: 'schedule',
      actionKind: 'schedule_note_add',
      targetId: `${input.schedule_id}:${input.submission_id}`,
      expectedRevision: input.expected_schedule_instance_id,
      payload: input,
      confirmRetry: options?.confirmRetry,
      // Refusing a second attempt says nothing about the first append.
      classifyError: error => !options?.confirmRetry && refusedScheduleNote(error) ? 'rejected' : 'reconciling',
    },
    () => apiMutate<void>('POST', '/api/v1/tools/' + noteTool, input, {
      decode(value, status) {
        if (status !== 200 || author.kind !== 'signed_in' || !confirmsScheduleNote(value, input, author)) {
          throw new Error('메모 저장을 확인할 수 없습니다.')
        }
      },
    }),
  )
}

export function confirmsScheduleNote(
  value: unknown,
  input: Submission,
  author: Extract<AuthSession, { kind: 'signed_in' }>,
): boolean {
  if (!isRecord(value) || value.submission_id !== input.submission_id) return false
  const data = completedToolData(value, noteTool)
  if (!data || data.status !== 'ok' || data.error != null || data.error_code != null
    || ('ok' in data && data.ok !== true) || ('success' in data && data.success !== true)
    || ('schedule_id' in data && data.schedule_id !== input.schedule_id)
    || ('submission_id' in data && data.submission_id !== input.submission_id)
    || !isCount(data.note_count) || data.note_count < 1
    || data.schedule_instance_id !== input.expected_schedule_instance_id) return false
  const note = readNote(data.note, input.schedule_id)
  return note?.body === input.body && note.author === author.accountId
    && ((author.role === 'admin' && note.kind === 'human_operator')
      || (author.role === 'worker' && note.kind === 'automated_actor'))
}

// The same HTTP status can describe either a refusal or an uncertain append.
export function refusedScheduleNote(error: ApiError): boolean {
  if (error.kind === 'forbidden' || error.kind === 'unauthorized' || error.kind === 'csrf_rejected') return true
  if (error.kind !== 'validation' || error.status !== 400) return false
  const reply = error.body
  if (!isRecord(reply) || reply.ok !== false || 'submission_id' in reply
    || ('success' in reply && reply.success !== false)) return false
  const result = reply.result
  return isRecord(result) && result.tool_name === noteTool && result.disposition === 'failed'
    && result.effect_disposition === 'proven_pre_effect'
    && !(isRecord(result.data) && (result.data.status === 'ok' || 'note' in result.data))
}
