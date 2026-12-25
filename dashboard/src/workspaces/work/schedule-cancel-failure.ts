import type { ApiError } from '../../core/transport'
import { isRecord } from '../../lib/type-guards'

export function scheduleCancelFailure(error: ApiError, requestedScheduleId: string): string {
  const body = error.body
  if (error.status !== 400 || !isRecord(body) || body.ok !== false || !isRecord(body.data)) return error.message
  const data = body.data
  if (data.error_kind !== 'queued_wake_withdrawal_failed' || data.schedule_id !== requestedScheduleId
    || !isRecord(data.withdrawal)) return error.message

  const { stage, reason, keeper_name: keeper, directory_entry: entry } = data.withdrawal
  if (stage === 'discover' || stage === 'verify') {
    const step = stage === 'discover' ? '대기열 탐색' : '최종 확인'
    if (reason === 'invalid_keeper_directory' && typeof entry === 'string' && entry !== '') {
      return `${step} 중 Keeper 이름 규칙에 맞지 않는 디렉터리 ‘${entry}’에서 대기열을 발견했습니다.`
    }
    if (reason === 'discovery_unavailable') {
      if (entry === undefined) return `${step} 중 Keeper 대기열 목록을 읽을 수 없습니다.`
      if (typeof entry === 'string' && entry !== '') return `${step} 중 대기열 디렉터리 ‘${entry}’를 읽을 수 없습니다.`
    }
  }
  if (typeof keeper !== 'string' || keeper === '') return error.message

  switch (reason) {
    case 'queue_unreadable':
      if (stage === 'inspect') return `Keeper ‘${keeper}’의 대기열을 읽을 수 없습니다.`
      if (stage === 'verify') return `최종 확인에서 Keeper ‘${keeper}’의 대기열을 읽을 수 없습니다.`
      break
    case 'transfer_pending':
      if (stage === 'inspect' || stage === 'verify') return `Keeper ‘${keeper}’에서 진행 중인 대기열 이전을 복구한 뒤 다시 시도하세요.`
      break
    case 'withdrawal_failed':
      if (stage === 'withdraw') return `Keeper ‘${keeper}’의 대기열에서 예약 실행을 철회하지 못했습니다.`
      break
    case 'wake_still_pending':
      if (stage === 'verify') return `최종 확인에서 Keeper ‘${keeper}’의 대기열에 예약 실행이 남아 있습니다.`
  }
  return error.message
}
