import { useEffect, useMemo, useRef, useState } from 'react'
import { decodeGateTimeline, resolveGateApproval } from '../../api/dashboard-gate'
import { decodeAskAnswerRefusal, readAskAnswerRecorded } from '../../api/keeper-asks'
import { decisionFailureText, mayBeDecided, readKeeperToolApprovals } from '../../api/keeper-tool-approvals'
import { DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { authSession, canWriteWorkspaceContent, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { mutationOutbox, runOutboxMutation } from '../../core/mutation-outbox'
import { gateDecisionPath } from '../../lib/gate-decision-route'
import { GATE_DECISION_LOCKED } from '../../lib/gate-approval-labels'
import { extractObserverTopics, subscribeObserverFrames, subscribeObserverReconnect, subscribeObserverResync } from '../../core/observer'
import { followReads, type ServerRead } from '../../core/observer-notice'
import { resourceCache } from '../../core/resource-cache'
import { apiGet, apiMutate, decodeFailed } from '../../core/transport'
import { isRecord } from '../../lib/type-guards'
import { toolDecisionTarget } from '../../shell/inbox-decisions'
import { refreshPendingHitl, rereadHitlAfterDecision } from '../../shell/shell-state'
import { readGatePayload } from '../work/approval-input-preview'
import { answerInput, inputTopic, loadInputRequests, type InputResponse } from './connector-input'
import { useInputDrafts } from './connector-input-draft'
import { approvalRow, askRow, inputRow, decisionPage, gatePage, settlementPage, type DecisionPage, type DecisionSource, type GateScope, type TimelineDecision } from './connector-decision-model'
import { readTimelineAsks } from './connector-questions'

type ReadSource = DecisionSource | 'history'
const topics: Readonly<Record<ReadSource, readonly string[]>> = {
  inputs: [inputTopic],
  history: [],
  asks: ['ask', 'keeper_ask', 'keeper_asks_changed'],
  approvals: [],
  gate: ['approval:pending', 'approval:resolved', 'approval:summary_updated'],
}
/**
 * The server reads a source follows by the notices that name them. The Gate list is the Gate queue. The server
 * sends `tool_approval_waits` when a wait changes and again once its decision is recorded, so the waits and the
 * decision history both follow it. The alias `tool_approval` also comes with every change of a Keeper's queue.
 */
const followedReads: Readonly<Record<ReadSource, readonly ServerRead[]>> = {
  inputs: [], history: ['tool_approvals'], asks: [], approvals: ['tool_approvals'], gate: ['gate_queue'],
}
const labels = { inputs: 'MCP 입력', history: '도구 결정', asks: 'AskUser', approvals: '도구 승인', gate: 'Gate' }

type ReadScope = GateScope | 'recent-questions'

async function load(source: ReadSource, readers: ReadonlySet<string>, personal: boolean,
  signal: AbortSignal, force: boolean, scope: ReadScope, before?: string): Promise<DecisionPage> {
  if (!readers.size) return { rows: [] }
  switch (source) {
    case 'inputs': {
      if (!canWriteWorkspaceContent(authSession.peek())) return { rows: [] }
      const items = await loadInputRequests(signal)
      if (!items) return { rows: [], temporaryFailure: true, issue: '입력 요청을 확인할 수 없습니다.' }
      return decisionPage(items.filter(item => !item || (readers.has(item.keeper) && item.expires > performance.now()))
        .map(item => item ? inputRow(item) : null))
    }
    case 'asks': {
      const asks = await readTimelineAsks(signal, readers, scope === 'recent-questions', force)
      return { ...decisionPage(asks.rows.map(askRow)), earlierByKeeper: asks.earlierByKeeper }
    }
    case 'approvals': {
      const res = await readKeeperToolApprovals({ signal, noStore: force })
      if (!res.ok) throw new Error(res.error.message)
      return decisionPage(res.value.filter(item => readers.has(item.keeper)).map(approvalRow))
    }
    case 'history': {
      const path = personal ? '/api/v1/external-activity/mine/decisions' : '/api/v1/external-activity/decisions'
      const res = await apiGet<unknown>(path + (before ? '?' + new URLSearchParams({ before }) : ''),
        { signal, cache: 'no-store' })
      if (!res.ok) throw new Error(res.error.message)
      return settlementPage(res.value, readers, before)
    }
    case 'gate': {
      if (scope === 'recent-questions') throw new Error('Gate 조회 범위가 다릅니다.')
      const path = personal ? '/api/v1/external-activity/mine/gate' : '/api/v1/external-activity/gate'
      const query = new URLSearchParams()
      if (scope === 'reject') query.set('resolution', 'reject')
      if (force) query.set('force', '1')
      const res = await apiGet(path + (query.size ? '?' + query : ''), {
        signal, bodyFormat: 'text', cache: 'no-store',
        // Capture each input token before numeric conversion or duplicate-key collapse.
        decode: text => {
          const raw = readGatePayload(text)
          if (!isRecord(raw)) throw new Error('승인 응답을 확인할 수 없습니다.')
          const timeline = decodeGateTimeline(raw)
          // A pre-upgrade server might ignore the filter and return a
          // recent page without any rejections. Keep its independent queue.
          const confirmed = scope === 'reject'
            ? raw.resolution_scope === 'reject' && !timeline.resolved?.rows.some(row => row.decision !== 'reject')
            : raw.resolution_scope === undefined || raw.resolution_scope === 'all'
          return gatePage(confirmed ? timeline : { ...timeline, resolved: null }, readers, raw.identity_operations, scope)
        },
      })
      if (!res.ok) throw new Error(res.error.message)
      return res.value
    }
  }
}

function mergeHistory(prior: DecisionPage, snapshot: DecisionPage, before?: string): DecisionPage {
  if (before) {
    const seen = new Set(prior.rows.map(row => row.id))
    const older = snapshot.rows.filter(row => !seen.has(row.id))
    return {
      ...snapshot, rows: [...prior.rows, ...older],
      issue: older.length !== snapshot.rows.length ? '중복된 결정 제외' : snapshot.issue,
      coverage: snapshot.coverage ?? prior.coverage,
    }
  }
  // Reuse the older tail only when the new page overlaps it, so a burst
  // larger than a page never hides a gap or an intervening new cursor.
  const ids = new Set(snapshot.rows.map(row => row.id))
  if (!snapshot.next || !prior.rows.some(row => ids.has(row.id))) return snapshot
  return { ...snapshot, rows: [...snapshot.rows, ...prior.rows.filter(row => !ids.has(row.id))], next: prior.next }
}

// A change while reading invalidates that sample immediately. Finish that
// read and take one new sample so even shared GET flights cannot revive it.
function useSource(source: ReadSource, readers: ReadonlySet<string>, personal: boolean, settled?: Set<string>, scope: ReadScope = 'all') {
  const [received, publish] = useState<{ scope: ReadScope; page: DecisionPage } | null>(null)
  const [pending, setPending] = useState(true)
  const current = useRef<DecisionPage | null>(null)
  const refresh = useRef<() => void>(() => {})
  const retry = useRef<() => void>(() => {})
  const older = useRef<() => void>(() => {})
  useEffect(() => {
    const epoch = currentSessionEpoch()
    const ctrl = new AbortController()
    let expiryTimer: ReturnType<typeof setTimeout> | undefined
    let dirty = false
    let running = false
    const active = () => !ctrl.signal.aborted && isEpochCurrent(epoch)
    let prior: DecisionPage | null = null
    let failedBefore: string | undefined
    async function read(force: boolean, before?: string) {
      if (!active() || (before && running)) return
      current.current = null
      setPending(true)
      if (running) { dirty = true; return }
      running = true
      do {
        dirty = false
        const check = mutationOutbox.captureRead('approval',
          source === 'asks' ? ['ask_answer'] : source === 'approvals' ? ['tool_approval']
            : source === 'gate' ? ['gate_resolve', 'gate_retry'] : [])
        const snapshot = await load(source, readers, personal, ctrl.signal, force || check.pending, scope, before).catch(() => null)
        if (!active()) return
        // A terminal decision stays final even when a newer head replaces
        // this page, or an observer invalidation supersedes this read.
        if (settled && snapshot) for (const row of snapshot.rows) settled.add(row.id)
        if (!dirty) {
          // A request can outlive a filter or a Keeper selection. Only the
          // active, validated rows on this page attest to those requests.
          if (check.pending && snapshot) {
            if (source === 'asks') check.release(['ask_answer'], snapshot.rows.flatMap(({ decision, outcome }) =>
              decision.kind === 'ask' && outcome === 'waiting' ? [decision.item.askId] : []))
            if (source === 'approvals') check.release(['tool_approval'], snapshot.rows.flatMap(({ decision }) =>
              decision.kind === 'approval' ? [toolDecisionTarget(decision.item)] : []))
            if (source === 'gate') check.release(['gate_resolve', 'gate_retry'], snapshot.rows.flatMap(({ decision }) =>
              decision.kind === 'gate' ? [decision.item.id] : []))
          }
          // Keep only immutable history on failure. A valid page may have
          // zero visible rows but still move the cursor past exclusions.
          const history = source === 'history' ? prior : null
          failedBefore = snapshot ? undefined : before
          const next: DecisionPage = !snapshot
            ? { ...(history ?? { rows: [] }), issue: '기록을 불러오지 못했습니다.' }
            : history ? mergeHistory(history, snapshot, before) : snapshot
          if (source === 'inputs') {
            clearTimeout(expiryTimer)
            const expires = next.rows.reduce((t, row) => row.decision.kind === 'input'
              ? Math.min(t, row.decision.item.expires) : t, Infinity)
            if (Number.isFinite(expires)) {
              expiryTimer = setTimeout(() => { void read(true) },
                Math.min(2_147_483_647, Math.max(1, Math.ceil(expires - performance.now()))))
            }
          }
          current.current = next
          prior = next
          publish({ scope, page: next })
          setPending(false)
        }
        before = undefined
        force = true
      } while (dirty)
      running = false
    }
    const refreshHead = () => void read(true)
    refresh.current = refreshHead
    retry.current = () => void read(true, failedBefore)
    older.current = () => { if (prior?.next) void read(false, prior.next) }
    const unsubscribe = subscribeObserverFrames(frame => {
      if (!extractObserverTopics(frame).some(topic => topics[source].includes(topic))) return
      if (source === 'inputs' && isRecord(frame.data) && Array.isArray(frame.data.scope)
        && frame.data.scope[0] === 'keeper' && !readers.has(frame.data.scope[1])) return
      refreshHead()
    })
    // The reconnect listener below reads the head again.
    const stopFollowing = followReads(followedReads[source], (_due, cause) => {
      if (cause === 'changed') refreshHead()
    })
    const resync = subscribeObserverResync(refreshHead)
    const reconnect = subscribeObserverReconnect(refreshHead)
    void read(false)
    return () => {
      current.current = null
      clearTimeout(expiryTimer)
      ctrl.abort()
      unsubscribe()
      stopFollowing()
      reconnect()
      resync()
    }
  }, [readers, source, personal, settled, scope])
  const page = received?.scope === scope ? received.page : null
  return {
    pending: pending || !page, page, retry, refresh, older, label: labels[source],
    current: (row: TimelineDecision) => current.current?.rows.includes(row) === true,
  }
}

export type Answer =
  | { readonly kind: 'chose'; readonly choice_ids: readonly string[] }
  | { readonly kind: 'wrote'; readonly text: string }
  | { readonly kind: 'skipped' }
export type Submission =
  | { readonly kind: 'input'; readonly response: InputResponse }
  | { readonly kind: 'ask'; readonly answers: readonly { question_id: string; response: Answer }[] }
  | { readonly kind: 'approval'; readonly decision: 'approve' | 'deny' }
  | { readonly kind: 'gate'; readonly decision: 'approve' }
  | { readonly kind: 'gate'; readonly decision: 'reject'; readonly reason: string }

type Receipt = { readonly ok: boolean; readonly message: string; readonly gateResolved?: true; readonly discardDraft?: boolean }
const unconfirmed: Receipt = { ok: false, message: '접수 여부를 확인할 수 없습니다. 최신 상태를 다시 확인해 주세요.' }

async function send({ decision, keeper, requestId }: TimelineDecision, submission: Submission): Promise<Receipt> {
  if (decision.kind === 'input' && submission.kind === 'input') return answerInput(decision.item, submission.response)
  if (decision.kind === 'ask' && submission.kind === 'ask') {
    const payload = {
      name: keeper,
      ask_id: requestId,
      answers: submission.answers,
    }
    const result = await runOutboxMutation<unknown>(
      {
        domain: 'approval',
        actionKind: 'ask_answer',
        targetId: requestId,
        payload,
        classifySuccess: (value) =>
          readAskAnswerRecorded(value, requestId) === true
            ? 'confirmed'
            : { kind: 'reconciling', error: decodeFailed('답변 기록 여부를 확인할 수 없습니다.') },
        classifyError: (error) => {
          const refusal = decodeAskAnswerRefusal(error.status, error.body, requestId)
          if (refusal === 'recording_unconfirmed') return 'reconciling'
          if (refusal !== null) return 'rejected'
          if (error.status !== null && error.status >= 500 && readAskAnswerRecorded(error.body, requestId) === false) {
            return 'rejected'
          }
          return error.kind === 'decode' || error.kind === 'network' || error.kind === 'timeout'
            || error.kind === 'aborted' || (error.status !== null && error.status >= 500)
            ? 'reconciling'
            : 'rejected'
        },
      },
      () =>
        apiMutate<unknown>('POST', '/api/v1/keepers/ask-answer', payload, {
          timeoutMs: DEFAULT_POST_TIMEOUT_MS,
        }),
    )
    if (result.ok) return readAskAnswerRecorded(result.value, requestId) === true
      ? { ok: true, message: '답변이 기록되었습니다.' } : unconfirmed
    if (result.error.code === 'outbox_reconciling' || result.error.code === 'outbox_target_in_flight') {
      return { ok: false, message: result.error.message }
    }
    switch (decodeAskAnswerRefusal(result.error.status, result.error.body, requestId)) {
      case 'answered': return { ok: false, message: '다른 화면에서 이미 답변한 질문입니다.' }
      case 'withdrawn': return { ok: false, message: '철회된 질문입니다.' }
      case 'keeper_shutting_down': return { ok: false, message: 'Keeper 종료 중으로 기록되지 않았습니다.' }
      case 'recording_unconfirmed': return unconfirmed
      case null: return result.error.status === 400 || result.error.status === 403
        ? { ok: false, message: '답변을 기록하지 못했습니다. 입력과 권한을 확인해 주세요.' } : unconfirmed
    }
  }
  if (decision.kind === 'approval' && submission.kind === 'approval') {
    const verb = submission.decision === 'approve' ? '승인' : '거절'
    const payload = {
      name: keeper,
      approval_id: requestId,
      tool_call_id: decision.item.toolCallId,
      decision: submission.decision,
    }
    const res = await runOutboxMutation<unknown>(
      {
        domain: 'approval',
        actionKind: 'tool_approval',
        targetId: toolDecisionTarget(decision.item),
        expectedRevision: decision.item.revision,
        payload,
        classifySuccess: (value) => {
          if (!isRecord(value) || value.decision !== submission.decision) {
            return {
              kind: 'reconciling',
              error: {
                ...decodeFailed('접수 여부를 확인할 수 없습니다.'),
                code: 'unconfirmed_tool_receipt',
              },
            }
          }
          const { settled, remembered } = value
          if ((settled === true && remembered === false) || (settled === false && remembered === true)) {
            return 'confirmed'
          }
          if (settled === false && remembered === false) {
            return {
              kind: 'rejected',
              error: {
                kind: 'conflict_cas',
                status: 200,
                code: 'tool_approval_not_waiting',
                message: `대기 중인 호출이 없어 ${verb} 결정을 적용하지 못했습니다.`,
                retryable: false,
              },
            }
          }
          return {
            kind: 'reconciling',
            error: {
              ...decodeFailed('접수 여부를 확인할 수 없습니다.'),
              code: 'unconfirmed_tool_receipt',
            },
          }
        },
        classifyError: (error) => (mayBeDecided(error) || error.kind === 'aborted' ? 'reconciling' : 'rejected'),
      },
      () =>
        apiMutate<unknown>('POST', '/api/v1/keepers/tool-approval', payload, {
          timeoutMs: DEFAULT_POST_TIMEOUT_MS,
        }),
    )
    if (!res.ok) {
      if (
        res.error.code === 'outbox_reconciling'
        || res.error.code === 'outbox_target_in_flight'
        || res.error.code === 'tool_approval_not_waiting'
      ) {
        return { ok: false, message: res.error.message }
      }
      if (res.error.code === 'unconfirmed_tool_receipt') return unconfirmed
      return mayBeDecided(res.error)
        ? unconfirmed
        : { ok: false, message: decisionFailureText(verb, res.error) }
    }
    if (!isRecord(res.value) || res.value.decision !== submission.decision) return unconfirmed
    const { settled, remembered } = res.value
    if (settled === true && remembered === false) return { ok: true, message: `도구 호출을 ${verb}했습니다.` }
    if (settled === false && remembered === true) return { ok: true, message: `같은 호출 재시도 시 적용할 ${verb} 결정을 저장했습니다.` }
    if (settled === false && remembered === false) return { ok: false, message: `대기 중인 호출이 없어 ${verb} 결정을 적용하지 못했습니다.` }
    return unconfirmed
  }
  if (decision.kind === 'gate' && submission.kind === 'gate') {
    const path = gateDecisionPath(decision.item.decisionRoute, authSession.peek())
    if (path === null) return { ok: false, message: GATE_DECISION_LOCKED }
    const res = await resolveGateApproval(requestId, submission.decision === 'approve'
      ? { decision: 'approve', rememberRule: false } : { decision: 'reject', reason: submission.reason }, path)
    const message = res.decision === 'approve' ? 'Gate 승인' : 'Gate 거절'
    const audited = res.audit_receipts.every(r => r.recorded)
    return { ok: audited, gateResolved: true, message: message + (audited ? ' 처리됨' : ' 처리됨 · 감사 기록 저장 실패') }
  }
  return unconfirmed
}

export function useTimelineDecisions(readers: ReadonlySet<string>, personal: boolean, gateScope: GateScope = 'all',
  taskLinked = false) {
  const epoch = currentSessionEpoch()
  const settled = useMemo(() => new Set<string>(), [readers, personal, epoch])
  const inputs = useSource('inputs', readers, personal)
  const inputDrafts = useInputDrafts(inputs.page, readers, epoch)
  // A Task can be opened and left without remounting this feed. Keep the
  // operator's own history choice, including an in-progress return to recent.
  const [choice, setIncludeEarlier] = useState<boolean>()
  const includeEarlier = taskLinked || choice === true
  const asks = useSource('asks', readers, personal, undefined, includeEarlier ? 'all' : 'recent-questions')
  const approvals = useSource('approvals', readers, personal)
  const gate = useSource('gate', readers, personal, undefined, gateScope)
  const history = useSource('history', readers, personal, settled)
  const sources = { inputs, asks, approvals, gate, history }
  const rows = useMemo(() => [...inputs.page?.rows ?? [], ...asks.page?.rows ?? [], ...gate.page?.rows ?? [],
    ...history.page?.rows ?? [], ...approvals.page?.rows.filter(row => !settled.has(row.id)) ?? []],
    [inputs.page, asks.page, approvals.page, gate.page, history.page, settled])
  const [feedback, setFeedback] = useState<Receipt | null>(null)
  const [sending, setSending] = useState<string | null>(null)
  // Drafts only live for this observer and ownership scope. A filter or
  // change of layout may unmount the card while the operator is writing.
  const [drafts, setDrafts] = useState(new Map<string, { at: number; replies: Map<string, Answer> }>())
  const answer = (id: string, at: number, questionId: string, value?: Answer) => setDrafts(previous => {
    const prior = previous.get(id)
    const replies = new Map(prior?.at === at ? prior.replies : undefined)
    if (value) replies.set(questionId, value)
    else replies.delete(questionId)
    return new Map(previous).set(id, { at, replies })
  })
  const [reasons, setReasons] = useState(() => new Map<string, string>())
  const gateKey = (row: TimelineDecision) => row.decision.kind === 'gate'
    ? JSON.stringify([row.id, row.decision.item.sequence, row.decision.item.input_hash]) : null
  const gateReason = (row: TimelineDecision) => {
    const key = gateKey(row)
    return key === null ? '' : reasons.get(key) ?? ''
  }
  const setGateReason = (row: TimelineDecision, reason: string) => {
    const key = gateKey(row)
    if (key === null) return
    setReasons(previous => {
      const next = new Map(previous)
      if (reason) next.set(key, reason)
      else next.delete(key)
      return next
    })
  }
  // The host removes a single-use input before its HTTP receipt arrives.
  // A complete refresh can already contain the next round on the same deadline.
  const active = useRef<{ id: string; source: DecisionSource; blocking: boolean } | null>(null)
  useEffect(() => {
    const current = active.current
    if (current?.source !== 'inputs' || !current.blocking || inputs.pending || !inputs.page
      || inputs.page.issue || inputs.page.rows.some(row => row.id === current.id)) return
    current.blocking = false
    setSending(null)
  }, [inputs.page, inputs.pending])
  const canWrite = (row: TimelineDecision) => row.outcome === 'waiting' && readers.has(row.keeper) && !settled.has(row.id)
    && (row.decision.kind !== 'input' || row.decision.item.expires > performance.now())
    && (row.decision.kind === 'gate'
      ? row.decision.inputSource !== null && gateDecisionPath(row.decision.item.decisionRoute, authSession.peek()) !== null
      : canWriteWorkspaceContent(authSession.peek()))
  const submit = async (row: TimelineDecision, submission: Submission) => {
    const read = sources[row.source]
    if (active.current?.blocking || !isEpochCurrent(epoch) || !canWrite(row) || !read.current(row)
      || row.decision.kind !== submission.kind) return
    const attempt = { id: row.id, source: row.source, blocking: true }
    active.current = attempt
    setSending(row.id)
    setFeedback(null)
    const result = await send(row, submission).catch(() => unconfirmed)
    // An older receipt must not unlock a newer send or replace its feedback.
    if (active.current !== attempt) return
    active.current = null
    if (!isEpochCurrent(epoch)) return
    if (result.gateResolved) setGateReason(row, '')
    if ((result.ok || result.discardDraft) && submission.kind === 'input') inputDrafts.clear(row.id)
    if (result.ok && submission.kind === 'ask') setDrafts(previous => {
      const next = new Map(previous)
      next.delete(row.id)
      return next
    })
    setSending(null)
    setFeedback({ ...result, message: `${row.keeper} · ${row.operation} — ${result.message}` })
    read.refresh.current()
    if (row.source === 'approvals') history.refresh.current()
    if (row.source === 'inputs') return
    // The server's `tool_approval_waits` notice marks the lists of approvals stale.
    if (row.source !== 'approvals') resourceCache.invalidateTopic(topics[row.source][0]!)
    // Shell Gate refreshes read the entire workspace, including unrelated requests.
    if (row.source === 'gate') return
    rereadHitlAfterDecision([row.source])
    void refreshPendingHitl(undefined, { sources: [row.source] })
  }
  const reads = Object.values(sources)
  return {
    personal, history, gate, asks, rows, reads, submit, sending, canWrite, feedback, drafts, answer, inputDrafts, gateReason, setGateReason,
    includeEarlier, setIncludeEarlier, taskLinked, changingHistory: choice !== undefined && asks.pending,
    dismiss: () => setFeedback(null),
    pending: reads.some(r => r.pending),
    incomplete: reads.some(r => r.page?.issue),
    refresh: () => reads.forEach(r => r.refresh.current()),
    fresh: (row: TimelineDecision) => !sources[row.source].pending && sources[row.source].current(row),
  }
}
export type DecisionControls = ReturnType<typeof useTimelineDecisions>
