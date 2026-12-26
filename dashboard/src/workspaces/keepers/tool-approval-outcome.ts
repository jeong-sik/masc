/** One question can be closed and then stopped before the tool is released.
 * The optional third field is the only decision such a stop may refine. */
export const settlementLabels = {
  approve: ['approved', '이번 호출 승인'],
  deny: ['rejected', '이번 호출 거절'],
  remembered_approve: ['approved', '이전 승인 결정을 동일한 호출에 적용'],
  remembered_deny: ['rejected', '이전 거절 결정을 동일한 호출에 적용'],
  remembered_withheld: ['interrupted', '권한 재확인 중 실행 중단 · 이전 결정은 재사용 불가'],
  timed_out: ['expired', '응답 기한 만료'],
  displaced: ['interrupted', '호출 ID 중복으로 요청 중단'],
  cancelled: ['interrupted', '요청 취소'],
  failed: ['interrupted', '승인 요청 처리 실패'],
  approve_stopped_denied: ['interrupted', '승인 후 실행 중단 · 권한 또는 요청 조건 변경', 'approve'],
  approve_stopped_timed_out: ['interrupted', '승인 후 실행 중단 · 확인 시간 초과', 'approve'],
  approve_stopped_cancelled: ['interrupted', '승인 후 실행 중단 · 확인 취소', 'approve'],
  approve_stopped_failed: ['interrupted', '승인 후 실행 중단 · 확인 실패', 'approve'],
  remembered_approve_stopped_denied: ['interrupted', '이전 승인 사용 후 실행 중단 · 권한 또는 요청 조건 변경', 'remembered_approve'],
  remembered_approve_stopped_timed_out: ['interrupted', '이전 승인 사용 후 실행 중단 · 확인 시간 초과', 'remembered_approve'],
  remembered_approve_stopped_cancelled: ['interrupted', '이전 승인 사용 후 실행 중단 · 확인 취소', 'remembered_approve'],
  remembered_approve_stopped_failed: ['interrupted', '이전 승인 사용 후 실행 중단 · 확인 실패', 'remembered_approve'],
} as const

export type Settlement = keyof typeof settlementLabels

export function isSettlement(value: string): value is Settlement {
  return Object.hasOwn(settlementLabels, value)
}
