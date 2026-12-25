import type { KeeperToolApprovalRow } from '../../api/keeper-tool-approvals'
import type { DashboardGateResponse, KeeperApprovalQueueItem, KeeperResolvedApprovalItem } from '../../types/gate'
import { isSecretJsonValue } from '../../components/primitives/structured-payload'
import { isNonBlank, isRecord } from '../../lib/type-guards'
import type { InputRequest } from './connector-input'
import type { TimelineAsk } from './connector-questions'
import { calendarDay, normalizeActivity } from './connector-timeline-model'
import { workScopes, type ActivityScope } from './connector-timeline-scope'

export type DecisionSource = 'asks' | 'approvals' | 'gate' | 'inputs'
interface IdentityOperation { readonly provider: string; readonly name: string }
export type Decision =
  | { readonly kind: 'input'; readonly item: InputRequest }
  | { readonly kind: 'ask'; readonly item: TimelineAsk }
  | { readonly kind: 'approval'; readonly item: KeeperToolApprovalRow }
  | { readonly kind: 'settled'; readonly askedAt: number; readonly result: Settlement }
  | { readonly kind: 'gate'; readonly item: KeeperApprovalQueueItem; readonly inputSource: string | null
    readonly originalInput: string | null; readonly identity?: IdentityOperation }
  | { readonly kind: 'resolved'; readonly item: KeeperResolvedApprovalItem; readonly identity?: IdentityOperation }

export const decisionStates = {
  waiting: '응답 대기', answered: '답변 기록', withdrawn: '질문 철회',
  expired: '시간 초과', interrupted: '요청 중단',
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
  readonly search: string
  readonly outcome: keyof typeof decisionStates
}

const connections = {
  inputs: { providerId: 'masc-input', providerLabel: 'MCP 입력' },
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
    flow: 'decision', source, decision, keeper, requestId,
    id: JSON.stringify(['decision', source, keeper, requestId]),
    ts, instant, day: instant ? calendarDay(instant) : '', connection, operation, scopes, outcome,
    search: normalizeActivity(['HITL', '결정', keeper, requestId, operation, connection.providerLabel,
      decisionStates[outcome], ...scopes.map(s => s.label), ...keywords].join(' ')),
  }
}

function unique(ids: readonly string[]) {
  return ids.every(isNonBlank) && new Set(ids).size === ids.length
}

export function inputRow(item: InputRequest): TimelineDecision {
  const keywords = [item.account, item.server, item.provider, item.label]
  if (item.prompt.kind === 'forms') keywords.push(...item.prompt.forms.map(form => form.message))
  return row('inputs', { kind: 'input', item }, item.keeper, item.id, item.ts, item.tool, 'waiting', null, keywords)
}

export function askRow(ask: TimelineAsk): TimelineDecision | null {
  if (!isNonBlank(ask.keeperName) || !isNonBlank(ask.askId) || !Number.isFinite(ask.askedAt)
    || !ask.questions?.length || !unique(ask.questions.map(q => q.questionId))
    || !ask.questions.every(q => isNonBlank(q.header) && isNonBlank(q.prompt)
      && (q.mode === 'SINGLE' || q.mode === 'MULTI') && typeof q.freeText?.allowed === 'boolean'
      && Array.isArray(q.choices) && unique(q.choices.map(c => c.choiceId))
      && q.choices.every(c => isNonBlank(c.label)) && (q.freeText.allowed || q.choices.length > 0))) return null
  const askEvent = (ts: number, outcome: TimelineDecision['outcome']) =>
    row('asks', { kind: 'ask', item: ask }, ask.keeperName, ask.askId, ts, ask.questions[0]!.header,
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
  if (!isNonBlank(item.keeper) || !isNonBlank(item.approvalId) || !isNonBlank(item.toolCallId)
    || !isNonBlank(item.tool) || !Number.isFinite(item.askedAt) || typeof item.args !== 'string'
    || typeof item.question !== 'string') return null
  return row('approvals', { kind: 'approval', item }, item.keeper, item.approvalId, item.askedAt,
    item.tool, 'waiting', null, [item.question, item.because])
}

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
} as const
type Settlement = keyof typeof settlementLabels

export function settlementPage(raw: unknown, readers: ReadonlySet<string>, before?: string): DecisionPage {
  if (!isRecord(raw) || raw.schema !== 'masc.tool_decisions.v1' || !Array.isArray(raw.entries)
    || !(raw.next === null || typeof raw.next === 'string' && /^[a-f0-9]{64}$/.test(raw.next)
      && raw.next === raw.entries.at(-1)?.id && raw.next !== before)) throw new Error('잘못된 승인 이력')
  const seen = new Set<string>()
  // Server visibility may exceed the mounted roster. Keep the server's
  // cursor above, but do not flag intentionally excluded rows as invalid.
  const visible = raw.entries.filter(entry => !isRecord(entry) || !isNonBlank(entry.keeper) || readers.has(entry.keeper))
  const rows = visible.map((entry): TimelineDecision | null => {
    if (!isRecord(entry) || !isNonBlank(entry.id) || !/^[a-f0-9]{64}$/.test(entry.id)
      || entry.id === before || seen.has(entry.id) || !isNonBlank(entry.keeper)
      || !isNonBlank(entry.approval_id) || !isNonBlank(entry.tool) || !isNonBlank(entry.outcome)
      || !Object.hasOwn(settlementLabels, entry.outcome)
      || ![entry.asked_at, entry.ts].every(ts => typeof ts === 'number' && ts > 0 && Number.isFinite(new Date(ts * 1000).getTime()))) return null
    seen.add(entry.id)
    const result = entry.outcome as Settlement
    const [state, label] = settlementLabels[result]
    return row('approvals', { kind: 'settled', askedAt: entry.asked_at as number, result },
      entry.keeper, entry.approval_id, entry.ts as number, entry.tool, state, null, [label])
  })
  const page = decisionPage(rows)
  return { ...page, next: raw.next ?? undefined, coverage: '도구 결정 · 이력 저장을 시작한 시점부터 표시' }
}

export interface DecisionPage {
  readonly rows: readonly TimelineDecision[]
  readonly issue?: string
  readonly temporaryFailure?: boolean
  readonly next?: string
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
function acceptedRows(raw: unknown, violations: readonly { index: number }[] = []): unknown[] {
  const skipped = new Set(violations.map(v => v.index))
  return Array.isArray(raw) ? raw.filter((_, i) => !skipped.has(i)) : []
}
const gateWork = (raw: unknown, violations?: readonly { index: number }[]) => acceptedRows(raw, violations)
  .map(item => isRecord(item) ? { task: item.task_id, goal: item.goal_id } : null)
const gateOriginals = (raw: unknown, violations?: readonly { index: number }[]) =>
  acceptedRows(raw, violations)
    .map(item => isRecord(item) && typeof item.original_input === 'string' ? item.original_input : null)

// Only the scoped Gate endpoint projects these labels. Do not extract
// identities from a truncated preview, a nested argument or the prompt.
function identityOperations(raw: unknown) {
  const label = (s: unknown): s is string =>
    isNonBlank(s) && !/[^A-Za-z0-9_.-]/u.test(s) && !isSecretJsonValue(s)
  const indexed = new Map<string, IdentityOperation | undefined>()
  if (Array.isArray(raw)) for (const record of raw) {
    if (!isRecord(record) || !isNonBlank(record.keeper) || !isNonBlank(record.approval_id)) continue
    const key = JSON.stringify([record.keeper, record.approval_id])
    indexed.set(key, indexed.has(key) || !label(record.provider_id) || !label(record.remote_name)
      ? undefined : { provider: record.provider_id, name: record.remote_name })
  }
  return (item: KeeperApprovalQueueItem | KeeperResolvedApprovalItem) => {
    if (item.tool_name !== 'identity_call') return
    const target = indexed.get(JSON.stringify([item.keeper_name, item.id]))
    if (!target) return
    if ('input' in item && item.input !== undefined && (!isRecord(item.input)
      || target.provider !== item.input.provider_id || target.name !== item.input.remote_name)) return
    return target
  }
}

export function gatePage(data: DashboardGateResponse, readers: ReadonlySet<string>, raw: Record<string, unknown>): DecisionPage {
  const problems: string[] = []
  const rows: TimelineDecision[] = []
  const identity = identityOperations(raw.identity_operations)
  if (!data.approval_queue || data.approval_queue_state.state !== 'ready') problems.push('승인 대기열 확인 불가')
  else {
    const work = gateWork(raw.approval_queue, data.approval_queue_violations)
    const originals = gateOriginals(raw.approval_queue, data.approval_queue_violations)
    for (const [i, item] of data.approval_queue.entries()) {
      if (!readers.has(item.keeper_name)) continue
      // readGatePayload replaces the preview and the original with their full
      // tokens when supplied. A row without an input still shows its status.
      const inputSource = item.input === undefined ? null : item.input_preview ?? null
      const ts = item.requested_at ? Date.parse(item.requested_at) / 1000 : null
      rows.push(row('gate', { kind: 'gate', item, inputSource, originalInput: originals[i] ?? null, identity: identity(item) }, item.keeper_name, item.id, ts,
        item.tool_name, gateOutcome(item), work[i] ?? null, ['승인 요청']))
    }
  }
  if (!data.recent_resolved) problems.push('최근 결정 확인 불가')
  const history = gateWork(raw.recent_resolved, data.recent_resolved_violations)
  for (const [i, item] of (data.recent_resolved ?? []).entries()) {
    if (!readers.has(item.keeper_name)) continue
    rows.push(row('gate', { kind: 'resolved', item, identity: identity(item) }, item.keeper_name, item.id,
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
