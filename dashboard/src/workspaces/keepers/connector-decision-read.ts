import { useEffect, useMemo, useRef, useState } from 'react'
import { normalizeDashboardGate, resolveGateApproval } from '../../api/dashboard-gate'
import { decodeAskAnswerRefusal, readAskAnswerRecorded } from '../../api/keeper-asks'
import { readKeeperToolApprovals } from '../../api/keeper-tool-approvals'
import { authSession, canManageWorkspaceContent, canWriteWorkspaceContent, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { extractObserverTopics, subscribeObserverFrames, subscribeObserverReconnect, subscribeObserverResync } from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { apiGet, apiMutate } from '../../core/transport'
import { isRecord } from '../../lib/type-guards'
import { refreshPendingHitl, rereadHitlAfterDecision } from '../../shell/shell-state'
import { readGatePayload } from '../work/approval-input-preview'
import { approvalRow, askRow, decisionPage, gatePage, type DecisionPage, type DecisionSource, type TimelineDecision } from './connector-decision-model'
import { readTimelineAsks } from './connector-questions'

const topics = {
  asks: ['ask', 'keeper_ask', 'keeper_asks_changed'],
  approvals: ['tool_approval', 'keeper_tool_approval_waits_changed', 'keeper_waiting_inventory_changed'],
  gate: ['gate', 'approval:pending', 'approval:resolved', 'approval:summary_updated'],
}
const labels = { asks: 'AskUser', approvals: '도구 승인', gate: 'Gate' }

async function load(source: DecisionSource, readers: ReadonlySet<string>, personal: boolean,
  signal: AbortSignal, force: boolean): Promise<DecisionPage> {
  if (!readers.size) return { rows: [] }
  switch (source) {
    case 'asks': {
      const asks = await readTimelineAsks(signal)
      return decisionPage(asks.filter(ask => readers.has(ask.keeper)).map(askRow))
    }
    case 'approvals': {
      const res = await readKeeperToolApprovals({ signal })
      if (!res.ok) throw new Error(res.error.message)
      const page = decisionPage(res.value.filter(item => readers.has(item.keeper)).map(approvalRow))
      return { ...page, coverage: '도구 승인 · 현재 응답을 기다리는 요청만 표시' }
    }
    case 'gate': {
      const path = personal ? '/api/v1/external-activity/mine/gate' : '/api/v1/external-activity/gate'
      const res = await apiGet(path + (force ? '?force=1' : ''), {
        signal, bodyFormat: 'text', cache: 'no-store',
        // Capture each input token before numeric conversion or duplicate-key collapse.
        decode: text => {
          const raw = readGatePayload(text)
          if (!isRecord(raw)) throw new Error('승인 응답을 확인할 수 없습니다.')
          return gatePage(normalizeDashboardGate(raw), readers, raw)
        },
      })
      if (!res.ok) throw new Error(res.error.message)
      return res.value
    }
  }
}

// A change while reading invalidates that sample immediately. Finish that
// read and take one new sample so even shared GET flights cannot revive it.
function useSource(source: DecisionSource, readers: ReadonlySet<string>, personal: boolean) {
  const [page, setPage] = useState<DecisionPage | null>(null)
  const [pending, setPending] = useState(true)
  const current = useRef<DecisionPage | null>(null)
  const refresh = useRef<() => void>(() => {})
  useEffect(() => {
    const epoch = currentSessionEpoch()
    const ctrl = new AbortController()
    let dirty = false
    let running = false
    const active = () => !ctrl.signal.aborted && isEpochCurrent(epoch)
    async function read(force: boolean) {
      if (!active()) return
      current.current = null
      setPending(true)
      if (running) { dirty = true; return }
      running = true
      do {
        dirty = false
        const snapshot = await load(source, readers, personal, ctrl.signal, force).catch(() => ({
          rows: [], issue: '기록을 불러오지 못했습니다.',
        }))
        if (!active()) return
        if (!dirty) {
          current.current = snapshot
          setPage(snapshot)
          setPending(false)
        }
        force = true
      } while (dirty)
      running = false
    }
    const retry = () => void read(true)
    refresh.current = retry
    const unsubscribe = subscribeObserverFrames(frame => {
      if (extractObserverTopics(frame).some(topic => topics[source].includes(topic))) retry()
    })
    const resync = subscribeObserverResync(retry)
    const reconnect = subscribeObserverReconnect(retry)
    void read(false)
    return () => {
      current.current = null
      ctrl.abort()
      unsubscribe()
      reconnect()
      resync()
    }
  }, [readers, source, personal])
  return {
    pending, page, retry: refresh, label: labels[source],
    current: (row: TimelineDecision) => current.current?.rows.includes(row) === true,
  }
}

export type Answer =
  | { readonly kind: 'chose'; readonly choice_ids: readonly string[] }
  | { readonly kind: 'wrote'; readonly text: string }
  | { readonly kind: 'skipped' }
export type Submission =
  | { readonly kind: 'ask'; readonly answers: readonly { question_id: string; response: Answer }[] }
  | { readonly kind: 'approval'; readonly decision: 'approve' | 'deny' }
  | { readonly kind: 'gate'; readonly decision: 'approve' }
  | { readonly kind: 'gate'; readonly decision: 'reject'; readonly reason: string }

type Receipt = { readonly ok: boolean; readonly message: string; readonly gateResolved?: true }
const unconfirmed: Receipt = { ok: false, message: '접수 여부를 확인할 수 없습니다. 최신 상태를 다시 확인해 주세요.' }

async function send({ decision, keeper, requestId }: TimelineDecision, submission: Submission): Promise<Receipt> {
  if (decision.kind === 'ask' && submission.kind === 'ask') {
    const result = await apiMutate<unknown>('POST', '/api/v1/keepers/ask-answer', {
      name: keeper, ask_id: requestId, answers: submission.answers,
    })
    if (result.ok) return readAskAnswerRecorded(result.value, requestId) === true
      ? { ok: true, message: '답변이 기록되었습니다.' } : unconfirmed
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
    const res = await apiMutate<unknown>('POST', '/api/v1/keepers/tool-approval', {
      name: keeper, approval_id: requestId, tool_call_id: decision.item.toolCallId, decision: submission.decision,
    })
    if (!res.ok || !isRecord(res.value) || res.value.decision !== submission.decision) return unconfirmed
    const { settled, remembered } = res.value
    const verb = submission.decision === 'approve' ? '승인' : '거절'
    if (settled === true && remembered === false) return { ok: true, message: `도구 호출을 ${verb}했습니다.` }
    if (settled === false && remembered === true) return { ok: true, message: `같은 호출 재시도 시 적용할 ${verb} 결정을 저장했습니다.` }
    if (settled === false && remembered === false) return { ok: false, message: `대기 중인 호출이 없어 ${verb} 결정을 적용하지 못했습니다.` }
    return unconfirmed
  }
  if (decision.kind === 'gate' && submission.kind === 'gate') {
    const res = await resolveGateApproval(requestId, submission.decision === 'approve'
      ? { decision: 'approve', rememberRule: false } : { decision: 'reject', reason: submission.reason })
    const message = res.decision === 'approve' ? 'Gate 승인' : 'Gate 거절'
    const audited = res.audit_receipts.every(r => r.recorded)
    return { ok: audited, gateResolved: true, message: message + (audited ? ' 처리됨' : ' 처리됨 · 감사 기록 저장 실패') }
  }
  return unconfirmed
}

export function useTimelineDecisions(readers: ReadonlySet<string>, personal: boolean) {
  const asks = useSource('asks', readers, personal)
  const approvals = useSource('approvals', readers, personal)
  const gate = useSource('gate', readers, personal)
  const sources = { asks, approvals, gate }
  const rows = useMemo(() => [...asks.page?.rows ?? [], ...approvals.page?.rows ?? [], ...gate.page?.rows ?? []],
    [asks.page, approvals.page, gate.page])
  const epoch = currentSessionEpoch()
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
  const locked = useRef(false)
  const canWrite = (row: TimelineDecision) => row.outcome === 'waiting' && readers.has(row.keeper)
    && (row.decision.kind === 'gate'
      ? row.decision.inputSource !== null && canManageWorkspaceContent(authSession.peek())
      : canWriteWorkspaceContent(authSession.peek()))
  const submit = async (row: TimelineDecision, submission: Submission) => {
    const read = sources[row.source]
    if (locked.current || !isEpochCurrent(epoch) || !canWrite(row) || !read.current(row)
      || row.decision.kind !== submission.kind) return
    locked.current = true
    setSending(row.id)
    setFeedback(null)
    const result = await send(row, submission).catch(() => unconfirmed)
    locked.current = false
    if (!isEpochCurrent(epoch)) return
    if (result.gateResolved) setGateReason(row, '')
    if (result.ok && submission.kind === 'ask') setDrafts(previous => {
      const next = new Map(previous)
      next.delete(row.id)
      return next
    })
    setSending(null)
    setFeedback({ ...result, message: `${row.keeper} · ${row.operation} — ${result.message}` })
    read.retry.current()
    resourceCache.invalidateTopic(topics[row.source][0]!)
    // Shell Gate refreshes read the entire workspace, including unrelated requests.
    if (row.source === 'gate') return
    rereadHitlAfterDecision([row.source])
    void refreshPendingHitl(undefined, { sources: [row.source] })
  }
  const reads = Object.values(sources)
  return {
    rows, reads, submit, sending, canWrite, feedback, drafts, answer, gateReason, setGateReason,
    dismiss: () => setFeedback(null),
    pending: reads.some(r => r.pending),
    incomplete: reads.some(r => r.page?.issue),
    refresh: () => reads.forEach(r => r.retry.current()),
    fresh: (row: TimelineDecision) => !sources[row.source].pending && sources[row.source].current(row),
  }
}
export type DecisionControls = ReturnType<typeof useTimelineDecisions>
