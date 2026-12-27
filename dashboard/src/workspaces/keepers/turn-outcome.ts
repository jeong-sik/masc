import type { KeeperTurnOutcome } from '../../__generated__/ConnectorFeedPost_turn.graphql'
import type { TurnOutcome } from './activity-summary-api'

export const outcomeLabels: Record<TurnOutcome, string> = {
  completed: '완료', errored: '오류', cancelled: '취소', save_failed: '저장 실패', stale_save: '늦은 저장',
  close_missing: '닫힘 기록 없음', process_exited: '프로세스 종료', rolled_over: '다음 턴으로 이어짐',
}

export function turnOutcomeLabel(outcome: KeeperTurnOutcome): string {
  switch (outcome) {
    case 'COMPLETED': return outcomeLabels.completed
    case 'ERRORED': return outcomeLabels.errored
    case 'CANCELLED': return outcomeLabels.cancelled
    case 'SAVE_FAILED': return outcomeLabels.save_failed
    case 'STALE_SAVE': return outcomeLabels.stale_save
    case 'CLOSE_MISSING': return outcomeLabels.close_missing
    case 'PROCESS_EXITED': return outcomeLabels.process_exited
    case 'ROLLED_OVER': return outcomeLabels.rolled_over
    default: {
      const unnamed: '%future added value' = outcome
      return `알 수 없는 결과 (${unnamed}). 페이지를 새로고침하세요.`
    }
  }
}
