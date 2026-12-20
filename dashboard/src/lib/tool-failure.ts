export const failureLabels = Object.freeze({
  dependency_unavailable: '필요한 기능·서비스 이용 불가', policy_rejection: '정책 거절', runtime_failure: '실행 오류',
  workflow_rejection: '작업 흐름 거절', operator_cancelled: '운영자 취소',
})

export type FailureClass = keyof typeof failureLabels
export const failureClasses = Object.freeze(Object.keys(failureLabels) as FailureClass[])
