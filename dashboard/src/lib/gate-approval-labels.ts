// Operator wording for Gate approval rows, shared by the Approvals surface and
// the Work Inbox so one queue row reads the same on both screens.

import type { ApprovalQueuePhase, GateDecisionSource, GateJudgeLane } from '../types/gate'

/** The row's phase as one of the four the server names, or null for any
 *  other value. It is here, beside the wording, so a screen that only words a
 *  row does not load the queue decoders to read its phase. */
export function decodeApprovalQueuePhase(raw: unknown): ApprovalQueuePhase | null {
  return raw === 'queued' || raw === 'judging' || raw === 'human_required' || raw === 'blocked'
    ? raw
    : null
}

export type ApprovalPhaseView = {
  key: ApprovalQueuePhase
  label: string
  detail: string
  severity: 'sev-info' | 'sev-warn' | 'sev-bad'
}

// A durable queue row can remain for hours after Auto Judge has already
// stopped. Project the closed summary/disposition states instead of calling
// every row "Human HITL": age is queue age, never model execution duration.
export function approvalPhaseView(phase: ApprovalQueuePhase): ApprovalPhaseView {
  switch (phase) {
    case 'blocked':
      return {
        key: 'blocked',
        label: '● 자동 판정 중단',
        detail: '자동 판정 실패 · 재개하거나 운영자 판정이 필요합니다',
        severity: 'sev-bad',
      }
    case 'human_required':
      return {
        key: 'human_required',
        label: '● 운영자 판정 필요',
        detail: '자동 판정 완료 · 운영자 판정이 필요합니다',
        severity: 'sev-warn',
      }
    case 'judging':
      return {
        key: 'judging',
        label: '● 자동 판정 중',
        detail: '자동 판정 진행 중',
        severity: 'sev-info',
      }
    case 'queued':
      return {
        key: 'queued',
        label: '● 판정 대기',
        detail: '판정 시작 대기',
        severity: 'sev-warn',
      }
  }
}

/** A Gate decision in the word of the button that makes it. */
export function gateDecisionLabel(decision: 'approve' | 'reject'): string {
  switch (decision) {
    case 'approve': return '승인'
    case 'reject': return '거절'
  }
}

export function decisionSourceBadge(source: GateDecisionSource | null) {
  switch (source) {
    case 'always_allowed': return { label: '자동 허용', tone: 'wk-badge--idle' }
    case 'auto_judge': return { label: '자동 판정', tone: 'wk-badge--info' }
    case 'human_operator': return { label: '운영자 판정', tone: 'wk-badge--brass' }
    case null: return null
  }
}

/** The model that judges first, and how many stand behind it. */
export function judgeModelText(lane: GateJudgeLane): string {
  return lane.status === 'available'
    ? `${lane.slots[0]}${lane.slots.length > 1 ? ` 외 ${lane.slots.length - 1}개` : ''}`
    : `읽지 못했습니다: ${lane.reason}`
}

/** Why a session has no buttons on a tool approval or a question whose `viewerCanAnswer` is false. */
export const KEEPER_ANSWER_LOCKED = '이 Keeper에 답할 권한이 없습니다. 개인 Keeper는 주인만, 운영 Keeper는 관리자만 답할 수 있습니다.'

export const GATE_DECISION_LOCKED = '이 요청에 답할 권한이 없습니다.'

/** The same for administrator decisions, a Goal confirmation and a failed schedule. */
export const ADMIN_DECISION_LOCKED = '이 결정은 관리자만 할 수 있습니다.'

/** The same for anyone, on a server that shows a workspace without changing it. */
export const READ_ONLY_DECISION_LOCKED = '이 서버에서는 결정할 수 없습니다.'
