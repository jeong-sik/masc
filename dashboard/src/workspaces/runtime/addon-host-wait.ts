import { isRecord } from '../../lib/type-guards'
import { configurationOf } from './addon-rack'
import { isServingWorker, type LaneAddonInstanceRow, type LaneAddonModelAttempt } from './types'

/** The host and the workshop both use Unix seconds. Never infer a deadline
 * from an observation time, a Keeper's schedule or the text of a request. */
function seconds(value: unknown): number | null {
  return typeof value === 'number' && value > 0 && Number.isFinite(new Date(value * 1000).getTime()) ? value : null
}

// Use the wire field names but validate each value independently at the boundary.
type RawModelAttempt = Partial<Record<keyof LaneAddonModelAttempt, unknown>>

function providerWait(attempt: RawModelAttempt | null) {
  const responses: string[] = []
  if (attempt?.http_429_observed === true) responses.push('한도 초과(HTTP 429)')
  if (attempt?.http_401_observed === true) responses.push('인증 필요(HTTP 401)')
  if (attempt?.http_403_observed === true) responses.push('접근 거절(HTTP 403)')
  return responses.length ? '모델 연결 한 곳 이상에서 ' + responses.join(' · ') : '모델 연결 대기'
}

function modelReason(value: unknown, attempt: RawModelAttempt | null) {
  switch (value) {
    case 'lane_unconfigured': return '모델 연결 미설정'
    case 'lane_off': return '모델 연결 꺼짐'
    case 'no_admitted_slots': return '사용할 수 있는 모델 연결 없음'
    case 'lane_registry_unavailable': return '모델 연결 목록 확인 필요'
    case 'every_slot_held': return '호출 가능한 모델 대기'
    case 'provider_unavailable': return providerWait(attempt)
    case 'provider_auth_refused': return '계정 인증 확인 필요'
    case 'provider_configuration_refused': return '모델 설정 확인 필요'
    case 'attempt_in_progress': return '기존 요청 처리 중'
    case 'patch_walk_ringing':
    case 'patch_walk_awaited': return '패치의 답 대기'
    case 'patch_walk_unanswered': return '패치에 다시 묻기 대기'
    case 'patch_walk_unheard': return '요청을 받은 패치 없음'
    case 'patch_walk_unreadable': return '패치 실행 기록 확인 필요'
    case 'patch_walk_held': return '패치가 쓰는 모델 대기'
    case 'patch_walk_refused': return '패치 실행 설정 확인 필요'
    default: return null
  }
}

interface ModelObservation {
  readonly job: string | null
  readonly onNextEvent: boolean
}

export interface HostWait extends ModelObservation {
  readonly id: string | null
  readonly label: string
  readonly kind: 'model' | 'operator' | 'source' | 'other'
  readonly until: number | null
}

export function hostWaits(instance: LaneAddonInstanceRow): HostWait[] {
  const waiting: unknown = instance.host_requests?.waiting
  if (!Array.isArray(waiting)) return []
  const owner = configurationOf(instance)
  const prefix = owner?.id.trim() && owner.revision.trim() ? owner.id + '/' : null
  const outputs = instance.package?.exact_outputs
  return waiting.filter(isRecord).map(item => {
    const reason = isRecord(item.reason) ? item.reason : null
    const attempt: RawModelAttempt | null = isRecord(item.model) ? item.model : null
    // A provider may quote the caller's input in its detail. Never inspect it
    // for a status, a deadline or the name of the job to open.
    const name = attempt?.job
    const job = typeof name === 'string' && prefix !== null && name.startsWith(prefix)
      && isRecord(outputs) && Object.hasOwn(outputs, name.slice(prefix.length))
      && isRecord(outputs[name.slice(prefix.length)]) ? name : null
    const model = modelReason(reason?.reason, job === null ? null : attempt)
    const status: Pick<HostWait, 'kind' | 'label'> = model !== null ? { kind: 'model', label: model }
      : reason?.reason === 'awaiting_operator' ? { kind: 'operator', label: '사용자 응답 대기' }
        : reason?.reason === 'source_unavailable' ? { kind: 'source', label: '입력 자료 확인 필요' }
          : { kind: 'other', label: '처리 대기' }
    return {
      id: typeof item.request_id === 'string' && item.request_id.trim() ? item.request_id : null,
      ...status, job: status.kind === 'model' ? job : null,
      onNextEvent: reason?.reason === 'provider_unavailable',
      until: reason?.reason === 'every_slot_held' || reason?.reason === 'patch_walk_held' ? seconds(reason.until) : null,
    }
  })
}

export function hostRequest(value: unknown) {
  if (!isRecord(value) || typeof value.request_id !== 'string' || !value.request_id.trim()) return
  return { id: value.request_id, deadline: seconds(value.deadline) }
}

export interface ModelWait extends ModelObservation {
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
    if (wait.id && unique.has(wait.id)) matches.set(wait.id, matches.has(wait.id) || wait.kind !== 'model' ? null : wait)
  }
  return matches
}
