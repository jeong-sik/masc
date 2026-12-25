// Creating, editing and cancelling a schedule through the schedule tools.
//
// The schedule screen and the Keeper Config card both open
// `ScheduleActionDialog`; what its answer is sent to, and how the ledger's
// reply is read, is the same for both.

import { apiMutate } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { scheduleCancelFailure } from './schedule-cancel-failure'
import type { ScheduleRow } from './schedule-observation'
import { isRecord } from '../../lib/type-guards'
import { asNonEmptyString } from '../../lib/json-coerce'

export type ScheduleWriteKind = 'create' | 'edit' | 'cancel'

export interface ScheduleWritten {
  readonly scheduleId: string | null
  /** The instance the ledger answered with. A cancel answers none. */
  readonly scheduleInstanceId: string | null
}

/**
 * Sends one write. `row` is the schedule being edited or cancelled and null
 * for a new one; `args` is what the dialog collected. The error is a sentence
 * for the person.
 */
export async function writeSchedule(
  kind: ScheduleWriteKind, row: ScheduleRow | null, args: Record<string, unknown>,
): Promise<Result<ScheduleWritten, string>> {
  const tool = kind === 'create' ? 'masc_schedule_create'
    : kind === 'cancel' ? 'masc_schedule_cancel'
    : row?.definition?.kind === 'lane' ? 'masc_schedule_lane_act_update' : 'masc_schedule_update'
  const body = row ? {
    ...args, schedule_id: row.scheduleId, expected_schedule_instance_id: row.scheduleInstanceId,
  } : args
  const result = await apiMutate<unknown>('POST', '/api/v1/tools/' + tool, body)
  if (!result.ok) {
    return err(kind === 'cancel' && row
      ? scheduleCancelFailure(result.error, row.scheduleId)
      : result.error.message)
  }
  if (!isRecord(result.value) || result.value.ok !== true) {
    return err('원장이 반환한 저장 결과를 확인할 수 없습니다.')
  }
  return ok({
    scheduleId: isRecord(result.value.data) ? asNonEmptyString(result.value.data.schedule_id) : null,
    scheduleInstanceId: isRecord(result.value.data)
      ? asNonEmptyString(result.value.data.schedule_instance_id)
      : null,
  })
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
    : '워크스페이스 구성원(Admin/Worker)만 예약 자동화를 추가·수정·취소할 수 있습니다.'
}

/** What to tell the person after a write went through. */
export function scheduleWriteNotice(kind: ScheduleWriteKind): string {
  return kind === 'create' ? '새 예약을 등록했습니다.'
    : kind === 'edit' ? '예약을 수정했습니다.' : '예약을 취소했습니다. 전체 이력에서 확인할 수 있습니다.'
}
