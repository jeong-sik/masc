import { isRecord } from '../../lib/type-guards'
import { isServingWorker, type LaneAddonInstanceRow } from './types'

/** The host and the workshop both use Unix seconds. Never infer a deadline
 * from an observation time, a Keeper's schedule or the text of a request. */
function seconds(value: unknown): number | null {
  return typeof value === 'number' && value > 0 && Number.isFinite(new Date(value * 1000).getTime()) ? value : null
}

function modelReason(value: unknown) {
  switch (value) {
    case 'lane_unconfigured': return '모델 연결 미설정'
    case 'lane_off': return '모델 연결 꺼짐'
    case 'no_admitted_slots': return '사용할 수 있는 모델 연결 없음'
    case 'lane_registry_unavailable': return '모델 연결 목록 확인 필요'
    case 'every_slot_held': return '모든 모델 연결 대기'
    case 'provider_unavailable': return '모델 연결 대기'
    case 'provider_auth_refused': return '계정 인증 확인 필요'
    case 'provider_configuration_refused': return '모델 설정 확인 필요'
    case 'attempt_in_progress': return '기존 요청 처리 중'
    default: return null
  }
}

export interface HostWait {
  readonly id: string | null
  readonly label: string
  readonly model: boolean
  readonly until: number | null
}

export function hostWaits(instance: LaneAddonInstanceRow): HostWait[] {
  const waiting: unknown = instance.host_requests?.waiting
  if (!Array.isArray(waiting)) return []
  return waiting.filter(isRecord).map(item => {
    const reason = isRecord(item.reason) ? item.reason : null
    const model = modelReason(reason?.reason)
    const label = model ?? (reason?.reason === 'awaiting_operator' ? '사용자 응답 대기'
      : reason?.reason === 'source_unavailable' ? '입력 자료 확인 필요' : '처리 대기')
    return {
      id: typeof item.request_id === 'string' && item.request_id.trim() ? item.request_id : null,
      label, model: model !== null,
      until: reason?.reason === 'every_slot_held' ? seconds(reason.until) : null,
    }
  })
}

export function hostRequest(value: unknown) {
  if (!isRecord(value) || typeof value.request_id !== 'string' || !value.request_id.trim()) return
  return { id: value.request_id, deadline: seconds(value.deadline) }
}

export interface ModelWait {
  readonly label: string
  readonly until: number | null
  readonly deadline: number | null
  readonly atRisk: boolean
}

// The same request number can recur in another installation. Within a live
// observation both the host record and the owning run must be unambiguous.
export function modelWaits(instance: LaneAddonInstanceRow, ids: readonly string[]) {
  const matches = new Map<string, HostWait | null>()
  if (!ids.length || !isServingWorker(instance)) return matches
  // A recording or delivery failure belongs to one request. A failed listing
  // or an unknown issue leaves the observation as a whole in doubt.
  const issue = instance.host_requests?.issue
  if (issue != null) {
    if (issue.kind !== 'result_delivery_failed' && issue.kind !== 'exact_record_failed' && issue.kind !== 'ask_record_failed') return matches
    if (typeof issue.request_id !== 'string' || !issue.request_id.trim()) return matches
    matches.set(issue.request_id, null)
  }
  const unique = new Set<string>()
  for (const id of ids) {
    if (unique.has(id)) matches.set(id, null)
    unique.add(id)
  }
  for (const wait of hostWaits(instance)) {
    if (wait.id && unique.has(wait.id)) matches.set(wait.id, matches.has(wait.id) || !wait.model ? null : wait)
  }
  return matches
}
