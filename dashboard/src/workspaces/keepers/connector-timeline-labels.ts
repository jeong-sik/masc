import { decisionStates } from './connector-decision-model'
import type { Flow, TimelineOutcome } from './connector-timeline-model'

export const flows = {
  in: '수신', out: '발신', tool: '도구 호출', patch: '패치', decision: '결정', change: '변경 알림',
} satisfies Record<Flow, string>

export const outcomes = {
  ...decisionStates,
  succeeded: '완료', failed: '실패', deferred: '보류', unsettled: '미확정', malformed: '상태 확인 불가',
  observed: '변경 감지', signal: '마지막 신호', pending: 'Keeper 대기열에 남음', attention: '전하지 않음',
} satisfies Record<TimelineOutcome, string>
