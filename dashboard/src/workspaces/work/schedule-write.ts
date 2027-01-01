// Creating, editing and cancelling a schedule through the schedule tools.
//
// The schedule screen and the Keeper Config card both open
// `ScheduleActionDialog`; what its answer is sent to, and how the ledger's
// reply is read, is the same for both.

import { classifyOutboxApiError, runOutboxMutation } from '../../core/mutation-outbox'
import { apiMutate, decodeFailed } from '../../core/transport'
import { err, type Result } from '../../lib/result'
import { scheduleTarget } from '../../lib/schedule-target'
import { scheduleCancelFailure } from './schedule-cancel-failure'
import type { ScheduleRow } from './schedule-observation'
import { creationRefused, lookupScheduleCreation, pendingScheduleCreation, scheduleAuthor, unknownRegistration } from './schedule-lookup'
import { duplicateSchedule, scheduleReceipt, type ScheduleWriteKind, type ScheduleWritten } from './schedule-receipt'

export type { ScheduleWriteKind, ScheduleWritten } from './schedule-receipt'

/**
 * Sends one write. `row` is the schedule being edited or cancelled and null
 * for a new one; `args` is what the dialog collected. The error is a sentence
 * for the person.
 */
export async function writeSchedule(
  kind: ScheduleWriteKind, row: ScheduleRow | null, args: Record<string, unknown>,
): Promise<Result<ScheduleWritten, string>> {
  if (kind === 'create') {
    if (row || typeof args.schedule_id !== 'string' || !args.schedule_id.trim()) return err('예약 입력창을 다시 여세요.')
  } else if (!row?.scheduleInstanceId?.trim() || !scheduleRowChanges(row)[kind]) {
    return err('선택한 예약의 현재 버전을 확인할 수 없습니다. 예약을 다시 읽어 주세요.')
  }
  const tool = kind === 'create' ? 'masc_schedule_create'
    : kind === 'cancel' ? 'masc_schedule_cancel'
    : row?.definition?.kind === 'lane' ? 'masc_schedule_lane_act_update' : 'masc_schedule_update'
  const body = row ? {
    ...args, schedule_id: row.scheduleId, expected_schedule_instance_id: row.scheduleInstanceId,
  } : args
  const result = await submitSchedule(kind, row, body, '/api/v1/tools/' + tool)
  if (result.ok) return result
  const error = result.error
  if (kind === 'create' && pendingScheduleCreation(args.schedule_id)) {
    return err(unknownRegistration(args.schedule_id, error.message))
  }
  return err(kind === 'cancel' && row ? scheduleCancelFailure(error, row.scheduleId) : error.message)
}

export function submitSchedule(
  kind: ScheduleWriteKind, row: ScheduleRow | null, body: Record<string, unknown>, path: string, operator?: string,
) {
  const id = row?.scheduleId ?? String(body.schedule_id)
  if (kind === 'create' && pendingScheduleCreation(id)) return lookupScheduleCreation(body, path, operator)
  const author = kind === 'create' || operator !== undefined ? scheduleAuthor(operator) : undefined
  if ((kind === 'create' || operator !== undefined) && !author) {
    return Promise.resolve(err(decodeFailed('현재 사용자의 예약 권한을 확인하세요.')))
  }
  return runOutboxMutation<ScheduleWritten>(
    {
      domain: 'schedule',
      actionKind: `schedule_${kind}`,
      targetId: scheduleTarget(id, row?.scheduleInstanceId ?? null),
      expectedRevision: row?.scheduleInstanceId ?? null,
      payload: { path, body, operator },
      // A 400 can follow a write. Re-open a create only if the server
      // certifies this tool and ID stopped before the store.
      classifyError: error => {
        if (kind === 'create' && creationRefused(error, path, id)) return 'rejected'
        return error.status === 400 || (kind === 'create' && error.status === 409)
          || classifyOutboxApiError(error) === 'reconciling' ? 'reconciling' : 'rejected'
      },
    },
    async () => {
      const response = await apiMutate<unknown>('POST', path, body, {
        decode(raw, status) {
          if (status !== (kind === 'create' ? 201 : 200)) throw new Error('예약 변경의 완료를 확인하지 못했습니다.')
          return raw
        },
      })
      if (!response.ok) {
        if (kind !== 'create' || (response.error.status !== 400 && response.error.status !== 409)) return response
        const duplicate = duplicateSchedule(body, response.error.body, author)
        if (!duplicate) return response
        return duplicate.ok ? duplicate : err({ ...response.error, message: duplicate.error })
      }
      const saved = scheduleReceipt(kind, row, body, response.value, author)
      return saved.ok ? saved : err(decodeFailed(saved.error, 'invalid_schedule_receipt'))
    },
  )
}

/**
 * The changes a writer may ask for on a row. Only a schedule still waiting for
 * its time can be changed. An edit also needs the definition read whole: an
 * edit sends only the fields the dialog shows and the server rebuilds the
 * schedule from them, so editing a row whose definition did not read would
 * drop the rest of it.
 */
export function scheduleRowChanges(row: ScheduleRow): { readonly edit: boolean; readonly cancel: boolean } {
  const waiting = row.status === 'scheduled' || row.status === 'due'
  return { edit: waiting && row.definition !== null, cancel: waiting }
}

/** Why a session that reads schedules is offered no change. */
export function scheduleReadOnlyNotice(sharedReadOnly: boolean): string {
  return sharedReadOnly
    ? '이 서버에서는 예약을 추가·수정·취소할 수 없습니다.'
    : '작업 공간 구성원(Admin/Worker)만 예약 자동화를 추가·수정·취소할 수 있습니다.'
}

/** What to tell the person after a write went through. */
export function scheduleWriteNotice(kind: ScheduleWriteKind, written: ScheduleWritten): string {
  if (written.timing === 'calendar-disagrees') {
    return '저장된 반복 규칙은 일치합니다. 이 기기의 계산과 다른 다음 실행 시각을 원장에서 확인하세요. · ' + written.scheduleId
  }
  if (written.timing === 'zone-unavailable') {
    return '예약을 확인했습니다. 이 기기에서 첫 실행 시각을 확인할 수 없습니다. · ' + written.scheduleId
  }
  if (written.recovered) return '같은 예약을 확인했습니다. 새로 등록하지 않았습니다. · ' + written.scheduleId
  return kind === 'create' ? '새 예약을 등록했습니다.'
    : kind === 'edit' ? '예약을 수정했습니다.' : '예약을 취소했습니다. 전체 이력에서 확인할 수 있습니다.'
}

export function scheduleWriteTone(written: ScheduleWritten): 'success' | 'info' | 'warning' {
  if (written.timing === 'zone-unavailable' || written.timing === 'calendar-disagrees') return 'warning'
  return written.recovered ? 'info' : 'success'
}
