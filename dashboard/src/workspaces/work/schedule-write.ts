// Creating, editing and cancelling a schedule through the schedule tools.
//
// The schedule screen and the Keeper Config card both open
// `ScheduleActionDialog`; what its answer is sent to, and how the ledger's
// reply is read, is the same for both.

import { mutationOutbox } from '../../core/mutation-outbox'
import { apiMutate } from '../../core/transport'
import { err, type Result } from '../../lib/result'
import { scheduleCancelFailure } from './schedule-cancel-failure'
import type { ScheduleRow } from './schedule-observation'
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
  const targetId = row ? row.scheduleId : String(args.schedule_id)
  const outboxOutcome = await mutationOutbox.submit<unknown>(
    {
      domain: 'schedule',
      actionKind: `schedule_${kind}`,
      targetId,
      expectedRevision: row?.scheduleInstanceId ?? null,
      payload: { tool, ...body },
      // `create` uses a client-generated idempotent `schedule_id` that the dialog
      // retains for deliberate retry after transport loss.
      confirmRetry: kind === 'create',
    },
    () => apiMutate<unknown>('POST', '/api/v1/tools/' + tool, body),
  )
  if (!outboxOutcome.ok) {
    const error = outboxOutcome.error
    if (kind === 'create' && (error.status === 400 || error.status === 409)) {
      const duplicate = duplicateSchedule(body, error.body)
      if (duplicate !== null) return duplicate
    }
    if (kind === 'create' && ['network', 'timeout', 'decode', 'aborted', 'server'].includes(error.kind)) {
      return err('등록 결과를 확인하지 못했습니다. 이 창에서 재시도하면 같은 예약 번호를 씁니다. · ' + args.schedule_id)
    }
    return err(kind === 'cancel' && row
      ? scheduleCancelFailure(error, row.scheduleId)
      : error.message)
  }
  return scheduleReceipt(kind, row, body, outboxOutcome.value)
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
