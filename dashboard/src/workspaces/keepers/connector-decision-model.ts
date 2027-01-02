import type { GateTimeline, GateTimelinePending } from '../../api/dashboard-gate'
import type { KeeperToolApprovalRow } from '../../api/keeper-tool-approvals'
import type { KeeperApprovalQueueItem, KeeperResolvedApprovalItem } from '../../types/gate'
import { isSecretJsonValue } from '../../components/primitives/structured-payload'
import { isKeeperRequestId, isNonBlank, isRecord } from '../../lib/type-guards'
import type { InputRequest } from './connector-input'
import type { TimelineAsk } from './connector-questions'
import { calendarDay, normalizeActivity } from './connector-timeline-model'
import { workScopes, type ActivityScope } from './connector-timeline-scope'
import type { Gap } from './connector-timeline-unread'
import { isSettlement, settlementLabels, type Settlement } from './tool-approval-outcome'

export const decisionConnections = {
  inputs: { providerId: 'masc-input', providerLabel: 'MCP 입력' },
  asks: { providerId: 'masc-ask', providerLabel: 'AskUser' },
  approvals: { providerId: 'masc-approval', providerLabel: '도구 승인' },
  gate: { providerId: 'masc-gate', providerLabel: 'Gate' },
} as const

export type DecisionSource = keyof typeof decisionConnections
interface IdentityOperation { readonly provider: string; readonly name: string }
export type Decision =
  | { readonly kind: 'input'; readonly item: InputRequest }
  | { readonly kind: 'ask'; readonly item: TimelineAsk }
  | { readonly kind: 'approval'; readonly item: KeeperToolApprovalRow }
  | { readonly kind: 'settled'; readonly askedAt: number; readonly result: Settlement }
  | { readonly kind: 'gate'; readonly item: GateTimelinePending; readonly inputSource: string | null
    readonly identity?: IdentityOperation }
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

function row(source: DecisionSource, decision: Decision, keeper: string, requestId: string,
  ts: number | null, operation: string, outcome: TimelineDecision['outcome'],
  work: { task?: string | null; goal?: string | null } | null, keywords: readonly (string | null | undefined)[] = []): TimelineDecision {
  const date = ts !== null && ts > 0 ? new Date(ts * 1000) : null
  const instant = date && Number.isFinite(date.getTime()) ? date : null
  const connection = decisionConnections[source]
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
  if (!isNonBlank(item.keeper) || !isKeeperRequestId(item.approvalId) || !isKeeperRequestId(item.toolCallId)
    || !isNonBlank(item.tool) || !Number.isFinite(item.askedAt) || typeof item.args !== 'string'
    || typeof item.question !== 'string') return null
  return row('approvals', { kind: 'approval', item }, item.keeper, item.approvalId, item.askedAt,
    item.tool, 'waiting', null, [item.question, item.because])
}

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
      || !isKeeperRequestId(entry.approval_id) || !isNonBlank(entry.tool) || !isNonBlank(entry.outcome)
      || !isSettlement(entry.outcome)
      || ![entry.asked_at, entry.ts].every(ts => typeof ts === 'number' && ts > 0 && Number.isFinite(new Date(ts * 1000).getTime()))) return null
    seen.add(entry.id)
    const result = entry.outcome
    const [state, label] = settlementLabels[result]
    return row('approvals', { kind: 'settled', askedAt: entry.asked_at as number, result },
      entry.keeper, entry.approval_id, entry.ts as number, entry.tool, state, null, [label])
  })
  const page = decisionPage(rows)
  const last: unknown = raw.entries.at(-1)?.ts
  return { ...page, next: raw.next ?? undefined,
    reached: raw.next === null ? undefined : typeof last === 'number' ? last : Infinity, coverage: '도구 결정 · 이력 저장을 시작한 시점부터 표시' }
}

export type GateScope = 'all' | 'reject'

export interface DecisionPage {
  readonly rows: readonly TimelineDecision[]
  /** The list leaves out what was decided before this, in Unix seconds. */
  readonly reached?: number
  readonly earlierByKeeper?: ReadonlyMap<string, number>
  readonly issue?: string
  readonly temporaryFailure?: boolean
  readonly next?: string
  readonly coverage?: string
  readonly gateHistory?: {
    readonly scope: GateScope
    readonly windowMinutes: number
    readonly partial: boolean
    /** Resolutions retained after checking readers and duplicate IDs, before display filters. */
    readonly returned: number
  }
}

export type DecisionPages = Readonly<Record<DecisionSource | 'history', DecisionPage | null>>

/** What each list of decisions leaves out. A list that could not be read may
 *  have left out anything. A decision about a connected service stands under
 *  that service (see groupDecisions), and the lists do not say which. */
export function decisionGaps(pages: DecisionPages, connected: ReadonlySet<string>): Gap[] {
  const gaps: Gap[] = []
  for (const source of ['inputs', 'asks', 'approvals', 'gate'] as const) {
    const page = pages[source]
    const own = decisionConnections[source].providerId
    // An input names its service itself, connected here or not.
    const services = source === 'inputs' ? undefined : new Set<string>(source === 'asks' ? [own] : [own, ...connected])
    if (!page || (page.issue && !page.rows.length)) gaps.push({ kind: 'decision', until: Infinity, services })
    else if (page.reached === undefined) continue
    else if (source === 'asks') {
      for (const [keeper, count] of page.earlierByKeeper ?? []) {
        if (count > 0) gaps.push({ kind: 'decision', until: page.reached, services, keeper })
      }
    // A Gate that decided nothing in its whole window gives no reason to expect
    // more before it. How far back its list goes stands above the list. A list
    // that was cut short left decisions out even when it holds none.
    } else if (page.gateHistory?.partial || page.rows.some(row => row.decision.kind === 'resolved')) gaps.push({ kind: 'decision', until: page.reached, services })
  }
  const { history } = pages
  // A settled tool call stands under its own service, which the list does not say.
  if (!history || (history.issue && !history.rows.length)) gaps.push({ kind: 'decision', until: Infinity })
  else if (history.reached !== undefined) gaps.push({ kind: 'decision', until: history.reached })
  return gaps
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

function gateOutcome(item: GateTimelinePending): TimelineDecision['outcome'] {
  switch (item.phase) {
    case 'judging': return 'judging'
    case 'queued': return item.waitsForPerson ? 'waiting' : 'queued'
    case 'blocked':
    case 'human_required': return 'waiting'
  }
}

// Only the scoped Gate endpoint projects these labels. Do not extract
// identities from a truncated preview, a nested argument or the prompt.
function identityOperations(raw: unknown) {
  const label = (s: unknown): s is string =>
    isNonBlank(s) && !/[^A-Za-z0-9_.-]/u.test(s) && !isSecretJsonValue(s)
  const indexed = new Map<string, IdentityOperation | undefined>()
  if (Array.isArray(raw)) for (const record of raw) {
    if (!isRecord(record) || !isNonBlank(record.keeper) || !isKeeperRequestId(record.approval_id)) continue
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

export function gatePage({ queue, resolved, rowsLeftOut }: GateTimeline, readers: ReadonlySet<string>,
  operations: unknown, scope: GateScope = 'all'): DecisionPage {
  const problems: string[] = []
  const rows: TimelineDecision[] = []
  const identity = identityOperations(operations)
  if (!queue) problems.push('승인 대기열 확인 불가')
  for (const item of queue ?? []) {
    if (!readers.has(item.keeper_name)) continue
    // readGatePayload replaces the preview and the original with their full
    // tokens when supplied. A row without an input still shows its status.
    const inputSource = item.input === undefined ? null : item.input_preview ?? null
    const ts = item.requested_at ? Date.parse(item.requested_at) / 1000 : null
    rows.push(row('gate', { kind: 'gate', item, inputSource, identity: identity(item) }, item.keeper_name, item.id, ts,
      item.tool_name, gateOutcome(item), { task: item.task_id, goal: item.goal_id }, ['승인 요청']))
  }
  if (!resolved) problems.push('최근 결정 확인 불가')
  for (const item of resolved?.rows ?? []) {
    if (!readers.has(item.keeper_name)) continue
    rows.push(row('gate', { kind: 'resolved', item, identity: identity(item) }, item.keeper_name, item.id,
      Date.parse(item.resolved_at) / 1000, item.tool_name, item.decision === 'approve' ? 'approved' : 'rejected',
      { task: item.task_id, goal: item.goal_id }, [item.actor, item.decision_reason, item.decision_source]))
  }
  if (rowsLeftOut) problems.push('일부 기록 형식 오류')
  const result = decisionPage(rows)
  if (result.issue) problems.push(result.issue)
  const returned = result.rows.filter(row => row.decision.kind === 'resolved').length
  const partial = resolved?.partial || rowsLeftOut || !!result.issue
  const minutes = resolved?.windowMinutes
  const period = minutes && minutes % 60 === 0 ? `${minutes / 60}시간` : `${minutes}분`
  const label = scope === 'reject' ? 'Gate 거절' : 'Gate 결정'
  return {
    rows: result.rows, issue: problems.length ? problems.join(' · ') : undefined,
    coverage: resolved ? `${label} · 최근 ${period}${partial ? ' 중 일부' : ''} · ${returned}건` : undefined,
    gateHistory: resolved ? { scope, windowMinutes: resolved.windowMinutes, partial, returned } : undefined,
  }
}
