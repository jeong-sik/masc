import { authSession, canWriteWorkspaceContent, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { digestPayload, mutationOutbox } from '../../core/mutation-outbox'
import { decodeFailed, type ApiError } from '../../core/transport'
import { err, type Result } from '../../lib/result'
import { scheduleTarget } from '../../lib/schedule-target'
import { isRecord } from '../../lib/type-guards'
import { observedSchedule, type ScheduleAuthor, type ScheduleWritten } from './schedule-receipt'
import { confirmedToolCall } from './tool-receipt'

const creation = ['schedule_create'] as const

export function scheduleAuthor(operator?: string): ScheduleAuthor | undefined {
  const session = authSession.peek()
  if (session.kind !== 'signed_in' || !canWriteWorkspaceContent(session)
    || (operator !== undefined && (operator !== session.accountId || session.role !== 'admin'))) return undefined
  return { id: session.accountId, kind: session.role === 'admin' ? 'human_operator' : 'automated_actor' }
}

export function creationRefused(error: ApiError, path: string, id: string): boolean {
  const raw = error.body
  if (error.status !== 400 || !isRecord(raw) || raw.ok !== false || ('success' in raw && raw.success !== false)
    || !isRecord(raw.data) || raw.data.status !== 'error' || 'existing' in raw.data || 'existing_instance_id' in raw.data
    || ('schedule_id' in raw.data && raw.data.schedule_id !== id)) return false
  const proof = raw.schedule_creation
  return isRecord(proof) && proof.schedule_id === id && typeof proof.tool_name === 'string'
    && path === '/api/v1/tools/' + proof.tool_name && proof.effect_disposition === 'proven_pre_effect'
}

function pending(id: string) {
  const target = scheduleTarget(id, null)
  return mutationOutbox.reconcilingEntries.value.find(entry =>
    entry.domain === 'schedule' && entry.actionKind === 'schedule_create' && entry.targetId === target)
}

export function pendingScheduleCreation(id: unknown): boolean {
  return typeof id === 'string' && !!pending(id)
}

export function unknownRegistration(id: unknown, detail: string): string {
  return `${detail} · 예약 번호 ${id}. 등록 결과 확인은 조회만 합니다. 새로 등록하면 예약이 중복될 수 있습니다.`
}

/** A terminal schedule can be pruned. A missing row cannot prove that
 * the first request never ran, even with a client-chosen schedule ID. */
export async function lookupScheduleCreation(
  body: Record<string, unknown>, path: string, operator?: string, observedInstance?: string,
): Promise<Result<ScheduleWritten, ApiError>> {
  const id = body.schedule_id
  const attempt = typeof id === 'string' ? pending(id) : undefined
  const author = scheduleAuthor(operator)
  const epoch = currentSessionEpoch()
  const fail = (reason: string) => err(decodeFailed(reason, 'unconfirmed_schedule_creation'))
  if (!attempt || !author
    || attempt.payloadDigest !== digestPayload({ path, body, operator })) {
    return fail('처음 보낸 예약 요청과 일치하지 않습니다. 예약 이력을 확인하세요.')
  }
  const check = mutationOutbox.captureRead('schedule', creation)
  const reply = await confirmedToolCall('masc_schedule_get', { schedule_id: id })
  if (!reply.ok) return reply
  const saved = observedSchedule(body, reply.value.data, author)
  if (!saved.ok) return fail(saved.error)
  if (!isEpochCurrent(epoch) || (observedInstance !== undefined && saved.value.scheduleInstanceId !== observedInstance)
    || check.release(creation, [attempt.targetId]) !== 1) return fail('예약 상태가 바뀌었습니다. 이력을 확인하세요.')
  return saved
}
