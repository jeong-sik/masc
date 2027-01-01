import { humanFilterLabel, parseFilterExpr, type PatchbayCable } from '../../patchbay/patchbay-model'
import type { PlanEffect, TrialSkip } from '../../api/patchbay-plan-wire'

export const outcomes: Record<PlanEffect['kind'], string> = {
  wake: 'Keeper 수신 대상',
  forward: '다음 연결로 진행',
  refresh: '새로고침 요청 대상',
  act: '작업 요청 대상',
  panel: '심의 요청 대상',
  walk: '검토 요청 대상',
  gate_shut: '통과 조건이 닫혀 멈춤',
  gate_unread: '통과 조건을 확인할 수 없음',
  links_unread: '작업 또는 그룹의 목표 연결을 확인할 수 없음',
  no_member: '받을 그룹 구성원 없음',
  quorum_short: '배정할 수 있는 인원 부족',
  unread: '전달에 필요한 정보 확인 불가',
  withheld: '수신 권한으로 전달 보류',
  loop: '순환 방지를 위해 멈춤',
}

export const stopReasons: Record<TrialSkip['reason'], string> = {
  actor_excluded: '작성자 제외',
  goal_mismatch: '목표 범위 밖',
  tool_mismatch: '도구 조건 불일치',
  reference_missing: '필요한 첨부 자료 없음',
  filter_mismatch: '필터 조건 불일치',
  branch_mismatch: '분기 조건 불일치',
}

/** Keep the exact configured tool or goal visible next to the trial input.
 * This is the condition to check, never the reason for a missing effect. */
export function trialFilter(cable: PatchbayCable): string | null {
  const { whenFilter } = cable
  return parseFilterExpr(whenFilter).kind === 'any' ? null : humanFilterLabel(whenFilter)
}
