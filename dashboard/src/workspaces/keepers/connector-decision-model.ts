import type { KeeperToolApprovalRow } from '../../api/keeper-tool-approvals'
import type { DashboardGateResponse, KeeperApprovalQueueItem, KeeperResolvedApprovalItem } from '../../types/gate'
import { isRecord } from '../../lib/type-guards'
import type { TimelineAsk } from './connector-questions'
import { calendarDay, normalizeActivity } from './connector-timeline-model'
import { workScopes, type ActivityScope } from './connector-timeline-scope'

export type DecisionSource = 'asks' | 'approvals' | 'gate'
export type Decision =
  | { readonly kind: 'ask'; readonly item: TimelineAsk }
  | { readonly kind: 'approval'; readonly item: KeeperToolApprovalRow }
  | { readonly kind: 'gate'; readonly item: KeeperApprovalQueueItem; readonly inputSource: string | null }
  | { readonly kind: 'resolved'; readonly item: KeeperResolvedApprovalItem }

export const decisionStates = {
  waiting: '응답 대기', answered: '답변 기록', withdrawn: '질문 철회',
  approved: '승인', rejected: '거절', judging: '자동 판정 중', queued: '판정 대기',
} as const

export interface TimelineDecision {
  readonly flow: 'decision'
  readonly source: DecisionSource
  readonly decision: Decision
  readonly id: string
  readonly keeper: string
  readonly requestId: string
  readonly ts: number | null
  readonly instant: Date | null
  readonly day: string
  readonly connection: { providerId: string; providerLabel: string }
  readonly operation: string
  readonly scopes: readonly ActivityScope[]
  readonly goalSpecified: boolean
  readonly search: string
  readonly outcome: keyof typeof decisionStates
}

const connections = {
  asks: { providerId: 'masc-ask', providerLabel: 'AskUser' },
  approvals: { providerId: 'masc-approval', providerLabel: '도구 승인' },
  gate: { providerId: 'masc-gate', providerLabel: 'Gate' },
}

function row(source: DecisionSource, decision: Decision, keeper: string, requestId: string,
  ts: number | null, operation: string, outcome: TimelineDecision['outcome'],
  work: { task: unknown; goal: unknown } | null, keywords: readonly (string | null | undefined)[] = []): TimelineDecision {
  const date = ts !== null && ts > 0 ? new Date(ts * 1000) : null
  const instant = date && Number.isFinite(date.getTime()) ? date : null
  const connection = connections[source]
  const scopes = workScopes(work?.task, work?.goal)
  return {
    flow: 'decision', source, decision, keeper, requestId, goalSpecified: work !== null && work.goal !== null,
    id: JSON.stringify(['decision', source, keeper, requestId]),
    ts, instant, day: instant ? calendarDay(instant) : '', connection, operation, scopes, outcome,
    search: normalizeActivity(['HITL', '결정', keeper, requestId, operation, connection.providerLabel,
      decisionStates[outcome], ...scopes.map(s => s.label), ...keywords].join(' ')),
  }
}

function named(s: unknown): s is string {
  return typeof s === 'string' && s.trim() !== ''
}

function unique(ids: readonly string[]) {
  return ids.every(named) && new Set(ids).size === ids.length
}

export function askRow(ask: TimelineAsk): TimelineDecision | null {
  if (!named(ask.keeper) || !named(ask.askId) || !Number.isFinite(ask.askedAt)
    || !ask.questions?.length || !unique(ask.questions.map(q => q.questionId))
    || !ask.questions.every(q => named(q.header) && named(q.prompt)
      && (q.mode === 'SINGLE' || q.mode === 'MULTI') && typeof q.freeText?.allowed === 'boolean'
      && Array.isArray(q.choices) && unique(q.choices.map(c => c.choiceId))
      && q.choices.every(c => named(c.label)) && (q.freeText.allowed || q.choices.length > 0))) return null
  const askEvent = (ts: number, outcome: TimelineDecision['outcome']) =>
    row('asks', { kind: 'ask', item: ask }, ask.keeper, ask.askId, ts, ask.questions[0]!.header,
      outcome, { task: ask.taskId, goal: ask.goalId }, ['질문', ask.context,
        ...ask.questions.flatMap(q => [q.header, q.prompt, ...q.choices.map(c => c.label)])])
  const res = ask.resolution
  switch (res?.__typename) {
    case 'KeeperAskOpen': return res.open === true ? askEvent(ask.askedAt, 'waiting') : null
    case 'KeeperAskAnswered':
      return Number.isFinite(res.answeredAt) && Array.isArray(res.answeredQuestionIds)
        ? askEvent(res.answeredAt, 'answered') : null
    case 'KeeperAskWithdrawn':
      return Number.isFinite(res.withdrawnAt) ? askEvent(res.withdrawnAt, 'withdrawn') : null
    default: return null
  }
}

export function approvalRow(item: KeeperToolApprovalRow): TimelineDecision | null {
  if (!named(item.keeper) || !named(item.approvalId) || !named(item.toolCallId)
    || !named(item.tool) || !Number.isFinite(item.askedAt) || typeof item.args !== 'string'
    || typeof item.question !== 'string') return null
  return row('approvals', { kind: 'approval', item }, item.keeper, item.approvalId, item.askedAt,
    item.tool, 'waiting', null, [item.question, item.because])
}

export interface DecisionPage {
  readonly rows: readonly TimelineDecision[]
  readonly issue?: string
  readonly coverage?: string
}

// Ambiguous addresses cannot accept a decision, even on the first occurrence.
export function decisionPage(rows: readonly (TimelineDecision | null)[]): DecisionPage {
  const byId = new Map<string, TimelineDecision | null>()
  for (const entry of rows) {
    if (entry) byId.set(entry.id, byId.has(entry.id) ? null : entry)
  }
  const accepted = Array.from(byId.values()).filter(r => r !== null)
  return { rows: accepted, issue: accepted.length < rows.length ? '중복되거나 형식이 다른 요청 제외' : undefined }
}

function gateOutcome(item: KeeperApprovalQueueItem): TimelineDecision['outcome'] {
  switch (item.phase) {
    case 'judging': return 'judging'
    case 'queued':
      // Manual requests stay queued because they never start an automatic judgment.
      return item.summary_attempt_disposition.code === 'ready' && item.summary_status.status === 'not_requested'
        ? 'waiting' : 'queued'
    case 'blocked':
    case 'human_required': return 'waiting'
  }
}

// The ordinary Gate decoder trims optional strings and collapses malformed
// IDs to null. Pair accepted rows with the original IDs by wire position.
function gateWork(raw: unknown, violations: readonly { index: number }[] = []) {
  const skipped = new Set(violations.map(v => v.index))
  return Array.isArray(raw) ? raw.filter((_, i) => !skipped.has(i)).map(item =>
    isRecord(item) ? { task: item.task_id, goal: item.goal_id } : null) : []
}

export function gatePage(data: DashboardGateResponse, readers: ReadonlySet<string>, raw: Record<string, unknown>): DecisionPage {
  const problems: string[] = []
  const rows: TimelineDecision[] = []
  if (!data.approval_queue || data.approval_queue_state.state !== 'ready') problems.push('승인 대기열 확인 불가')
  else {
    const work = gateWork(raw.approval_queue, data.approval_queue_violations)
    for (const [i, item] of data.approval_queue.entries()) {
      if (!readers.has(item.keeper_name)) continue
      // readGatePayload replaces the preview with the full token when
      // supplied. A restricted account can still see the request status.
      const inputSource = item.input === undefined ? null : item.input_preview ?? null
      const ts = item.requested_at ? Date.parse(item.requested_at) / 1000 : null
      rows.push(row('gate', { kind: 'gate', item, inputSource }, item.keeper_name, item.id, ts,
        item.tool_name, gateOutcome(item), work[i] ?? null, ['승인 요청']))
    }
  }
  if (!data.recent_resolved) problems.push('최근 결정 확인 불가')
  const history = gateWork(raw.recent_resolved, data.recent_resolved_violations)
  for (const [i, item] of (data.recent_resolved ?? []).entries()) {
    if (!readers.has(item.keeper_name)) continue
    rows.push(row('gate', { kind: 'resolved', item }, item.keeper_name, item.id,
      Date.parse(item.resolved_at) / 1000, item.tool_name, item.decision === 'approve' ? 'approved' : 'rejected',
      history[i] ?? null, [item.actor, item.decision_reason, item.decision_source]))
  }
  const page = data.recent_resolved_page
  if (data.approval_queue_violations?.length || data.recent_resolved_violations?.length) problems.push('일부 기록 형식 오류')
  const result = decisionPage(rows)
  if (result.issue) problems.push(result.issue)
  return {
    rows: result.rows, issue: problems.length ? problems.join(' · ') : undefined,
    coverage: page ? `Gate 결정 · 최근 ${page.window_minutes}분${page.scan_exhausted || page.truncated ? ' 중 일부' : ''}` : undefined,
  }
}
