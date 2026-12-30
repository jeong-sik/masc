/** The page and the push worker use the same words. Keep user text
 * separate from translated labels and out of the click data. */
import { INBOX_COPY, type BilingualCopy } from '../../lib/ui-language'
import type { ApprovalQueuePhase } from '../../types/gate'

export function questionTitle(keeper: string): BilingualCopy {
  return { ko: `새 Keeper 질문 · ${keeper}`, en: `Keeper question · ${keeper}` }
}

export function installationBody(count: number): BilingualCopy {
  return { ko: `질문 ${count}개가 도착했습니다.`, en: count === 1 ? '1 new question' : `${count} new questions` }
}

export const GOAL_TITLE: BilingualCopy = { ko: 'Goal 완료 확인 요청', en: 'Confirm goal completion' }

const WAITING_FOR_APPROVAL: BilingualCopy = {
  ko: '승인이나 거절을 기다립니다.',
  en: 'Waiting for approval or rejection.',
}

/** Only the tool name can appear outside the dashboard. Its arguments and
 * the question can contain what the call would send. */
function toolDecision(tool: string, message: BilingualCopy): BilingualCopy {
  return { ko: `${tool} — ${message.ko}`, en: `${tool} — ${message.en}` }
}

export function toolApprovalCopy(keeper: string, tool: string) {
  return {
    title: { ko: `도구 승인 요청 · ${keeper}`, en: `Tool approval · ${keeper}` },
    body: toolDecision(tool, WAITING_FOR_APPROVAL),
  }
}

function gatePhaseText(phase: Exclude<ApprovalQueuePhase, 'judging'> | null): BilingualCopy {
  switch (phase) {
    case 'queued': return WAITING_FOR_APPROVAL
    case 'human_required': return { ko: '자동 판정이 사람에게 넘겼습니다.', en: 'The Auto Judge needs a human decision.' }
    case 'blocked': return {
      ko: '자동 판정이 멈췄습니다. 재개하거나 직접 판정하세요.',
      en: 'The Auto Judge stopped. Resume it or decide yourself.',
    }
    case null: return {
      ko: `판정 단계를 알 수 없습니다. 「${INBOX_COPY.ko}」에서 확인하세요.`,
      en: `Approval status unknown. Check the ${INBOX_COPY.en}.`,
    }
  }
}

export function gateApprovalCopy(keeper: string, tool: string, phase: Exclude<ApprovalQueuePhase, 'judging'> | null) {
  return {
    title: { ko: `Gate 승인 요청 · ${keeper}`, en: `Gate approval · ${keeper}` },
    body: toolDecision(tool, gatePhaseText(phase)),
  }
}
