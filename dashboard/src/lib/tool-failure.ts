export const failureLabels = Object.freeze({
  dependency_unavailable: '외부 서비스 응답 없음', policy_rejection: '정책 거절', runtime_failure: '실행 오류',
  workflow_rejection: '작업 흐름 거절', operator_cancelled: '운영자 취소',
})

export type FailureClass = keyof typeof failureLabels
export const failureClasses = Object.freeze(Object.keys(failureLabels) as FailureClass[])
