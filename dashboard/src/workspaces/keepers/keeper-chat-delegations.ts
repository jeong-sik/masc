import { useCallback, useEffect, useRef, useState } from 'react'
import { fetchDelegatedReply, type DelegatedReply } from '../../api/keeper-chat-delegation-reply'
import { fetchTurnCollaboration, type CollaborationBranch } from '../../api/keeper-turn-collaboration'
import { subscribeObserverFrames, subscribeObserverReconnect, subscribeObserverResync } from '../../core/observer'
import { html } from '../../lib/html'
import { ok } from '../../lib/result'
import type { ParsedTranscriptEntry } from './chat-blocks'
import { canShowEvidence } from './chat-message-visibility'
import { waitingWordsTurn } from './chat-receipts'
import type { TranscriptExpansion } from './keeper-chat-expansion'
import { keeperEvent, parseKeeperLiveObserverEvent } from './keeper-observer-events'
import { useKeeperRead } from './keeper-read'
import type { ChatTranscriptEntry } from './types'

/** Select reads, never infer a dispatch. The tool row and the eventual
 * assistant row can have different delivery keys across an approval.
 * An autonomous turn exists only on the optional internal transcript.
 * Its canonical tool steps already carry execution identities. */
export function delegationAnchors(
  direct: readonly ChatTranscriptEntry[], visible: readonly ParsedTranscriptEntry[], canRead: boolean,
): ReadonlyMap<string, 'turn' | 'waiting'> {
  const ids = new Map<string, 'turn' | 'waiting'>()
  if (!canRead) return ids
  const turns = new Map<string, Set<string>>()
  for (const row of direct) {
    if (row.turnRef && !row.autonomousTurn && row.role === 'tool' && row.toolName === 'masc_keeper_delegate') {
      const deliveries = turns.get(row.turnRef) ?? new Set<string>()
      const provenance = row.deliveryProvenance
      const key = provenance?.delivery_key
      if (provenance?.transcript_slot.kind === 'tool_delivery'
        && (key?.kind === 'operation' || key?.kind === 'operation_native' || key?.kind === 'operation_checkpoint')) {
        deliveries.add(key.operation_id)
      }
      turns.set(row.turnRef, deliveries)
    }
  }
  const anchored = new Set<string>()
  for (const entry of visible) {
    const { msg } = entry
    if (!msg.turnRef || msg.role !== 'assistant' || anchored.has(msg.turnRef)) continue
    const inline = msg.toolCalls?.some(call => !call.inferredName && call.name === 'masc_keeper_delegate'
      && (!msg.autonomousTurn || !!call.executionId))
    if (msg.autonomousTurn ? inline : canShowEvidence(entry, canRead) && (inline || turns.has(msg.turnRef))) {
      anchored.add(msg.turnRef)
      const key = msg.deliveryProvenance?.delivery_key
      const waiting = !msg.autonomousTurn && waitingWordsTurn(msg) === msg.turnRef
        && key?.kind === 'operation_native' && turns.get(msg.turnRef)?.has(key.operation_id)
      ids.set(msg.id, waiting ? 'waiting' : 'turn')
    }
  }
  return ids
}

const phases = {
  QUEUED: ['접수', 'info'], RUNNING: ['진행 중', 'info'], SUCCEEDED: ['실행 완료', 'ok'],
  FAILED: ['실행 실패', 'bad'], CANCELLED: ['취소됨', 'warn'], UNKNOWN: ['상태 미확인', 'warn'],
  '%future added value': ['상태 미확인', 'warn'],
} as const satisfies Record<CollaborationBranch['state'], readonly [string, string]>

export interface DelegationSource {
  readonly keeper: string
  readonly turn: string
  readonly epoch: number
  readonly followApproval?: boolean
  readonly openTurn: (turn: string) => void
  /** Hoisted disclosure state so virtualized row remounts preserve expanded panels. */
  readonly expansion?: Pick<TranscriptExpansion, 'details' | 'setDetail'>
}

// What the operator opened under one source turn. A row that scrolls out of the
// window and returns finds its panels open. A row the server no longer lists
// does not: opening a peer's answer again takes another click.
const scopeOf = ({ epoch, keeper, turn }: DelegationSource) => `delegation:${JSON.stringify([epoch, keeper, turn])}:`
const turnScope = (source: DelegationSource) => scopeOf(source) + 'turn:'
const replyKey = (source: DelegationSource, { peer, operationRef, execution }: CollaborationBranch) =>
  scopeOf(source) + 'reply:' + JSON.stringify([peer, operationRef, execution?.turnRef ?? ''])

function closeOthers(source: DelegationSource, shown: ReadonlySet<string> = new Set()) {
  if (!source.expansion) return
  const { details, setDetail } = source.expansion
  const turns = turnScope(source)
  for (const [key, open] of Object.entries(details)) {
    if (!open || shown.has(key) || !key.startsWith(scopeOf(source))) continue
    setDetail(key, false)
    if (key.startsWith(turns)) closeOthers({ ...source, turn: key.slice(turns.length) })
  }
}

function Reply({ selection }: { readonly selection: DelegatedReply }) {
  const { keeper, turn, peer, operation, execution } = selection
  const read = useKeeperRead(useCallback((signal: AbortSignal) =>
    fetchDelegatedReply({ keeper, turn, peer, operation, execution }, signal),
  [keeper, turn, peer, operation, execution]), false, true, { retainOnError: false })
  if (read.loading || (!read.received && read.error === null)) return html`<span role="status">답변을 불러오는 중…</span>`
  const again = html`<button type="button" className="btn-ghost kp-toggle-btn" onClick=${read.refresh}>답변 다시 조회</button>`
  const result = read.data
  if (!result) return html`<div className="kp-delegation-row"><span role="alert">답변 조회 요청에 실패했습니다.</span>${again}</div>`
  switch (result.status) {
    case 'AVAILABLE':
      return html`<div className="kp-delegate-prompt" role="region" aria-label=${peer + '의 답변'}>${result.text}</div>`
    case 'MISSING': return html`<div className="kp-delegation-row"><span role="status">저장된 최종 답변이 없습니다.</span>${again}</div>`
    case 'UNREADABLE': return html`<div className="kp-delegation-row"><span role="alert">동료의 대화 기록을 읽지 못했습니다.</span>${again}</div>`
    case 'AMBIGUOUS': return html`<div role="alert">일치하는 최종 답변이 여러 건입니다.</div>`
    case 'UNAVAILABLE': return html`<div role="status">이 위임의 답변을 확인할 수 없습니다.</div>`
    case 'REJECTED': return html`<div role="alert">서버가 조회를 거부했습니다. 대시보드와 서버 버전을 확인하세요.</div>`
  }
}

// Cancelling a queued operation closes it without a delegation completion
// notice. A failed execution, in contrast, can still wake the caller.
function awaitingReturn({ state, returns }: CollaborationBranch) {
  return state !== 'CANCELLED' && returns.length === 0
}

function Dispatch({ source, branch }: { readonly source: DelegationSource; readonly branch: CollaborationBranch }) {
  const [localExpanded, setLocalExpanded] = useState(false)
  const [label, tone] = phases[branch.state]
  const { peer, operationRef, execution, returns } = branch
  const toggleKey = replyKey(source, branch)
  const expanded = source.expansion ? (source.expansion.details[toggleKey] ?? false) : localExpanded
  const expand = (next: boolean) => {
    if (source.expansion) source.expansion.setDetail(toggleKey, next)
    else setLocalExpanded(next)
  }
  const reply = execution && branch.state === 'SUCCEEDED' ? {
    keeper: source.keeper, turn: source.turn, peer, operation: operationRef, execution: execution.turnRef,
  } : null
  return html`
    <li className="kp-block-card kp-block-card--delegate" data-state=${branch.state}>
      <div className="kp-delegation-row">
        <strong>${peer}</strong>
        <span className="kp-pill" data-tone=${tone}>${label}</span>
        ${awaitingReturn(branch) ? html`<span>요청자 수신 미확인</span>` : returns.map(hit => html`
          <button key=${hit.turnRef} type="button" className="btn-ghost kp-toggle-btn"
            title=${hit.turnRef} onClick=${() => source.openTurn(hit.turnRef)}>
            ${source.keeper} 수신 턴 보기
          </button>
        `)}
        ${reply && html`
          <button type="button" className="btn-ghost kp-toggle-btn" aria-expanded=${expanded}
            onClick=${() => expand(!expanded)}>${expanded ? '답변 접기' : '동료 답변 보기'}</button>
        `}
      </div>
      ${expanded && reply && html`<${Reply} key=${reply.execution} selection=${reply} />`}
    </li>
  `
}

// A turn may take several decisions and do unrelated work. Keep its own
// evidence under that turn, and only look it up when the operator opens it.
function ApprovalTurn({ source, turn }: { readonly source: DelegationSource; readonly turn: string }) {
  const [localExpanded, setLocalExpanded] = useState(false)
  const toggleKey = turnScope(source) + turn
  const expanded = source.expansion ? (source.expansion.details[toggleKey] ?? false) : localExpanded
  const expand = (next: boolean) => {
    if (source.expansion) source.expansion.setDetail(toggleKey, next)
    else setLocalExpanded(next)
    if (!next) closeOthers({ ...source, turn })
  }
  const label = turn.slice(turn.lastIndexOf('#'))
  return html`
    <div>
      <div className="kp-delegation-row">
        <button type="button" className="btn-ghost kp-toggle-btn" title=${turn}
          onClick=${() => source.openTurn(turn)}>후속 턴 ${label} 보기</button>
        <button type="button" className="btn-ghost kp-toggle-btn" aria-expanded=${expanded}
          onClick=${() => expand(!expanded)}>${expanded ? '이 턴의 위임 접기' : '이 턴의 위임 보기'}</button>
      </div>
      ${expanded && html`<${Evidence} source=${{ ...source, turn, followApproval: false }} successor />`}
    </div>
  `
}

function Evidence({ source, successor = false }: { readonly source: DelegationSource; readonly successor?: boolean }) {
  const { keeper, turn, followApproval } = source
  const read = useKeeperRead(useCallback(async (signal: AbortSignal) =>
    ok(await fetchTurnCollaboration(keeper, turn, signal, followApproval)),
  [keeper, turn, followApproval]), false, true, { retainOnError: false })
  const { data, refresh } = read
  const handoff = followApproval ? data?.approvalHandoff : undefined
  useEffect(() => {
    const outstanding = data?.branches.filter(b => b.relation === 'DISPATCHED'
      && (awaitingReturn(b) || b.state === 'QUEUED' || b.state === 'RUNNING'
        || b.state === 'UNKNOWN' || (b.state === 'SUCCEEDED' && !b.execution)))
    const request = () => { void refresh() }
    const frames = subscribeObserverFrames(({ data: raw }) => {
      // A missing intake is not a subscription to every future turn. A
      // decision picked up without a Hitl stimulus may never have one.
      // Reopen or refresh this selection to retry the historical scan.
      if (followApproval && !outstanding?.length) return
      const event = keeperEvent(raw)
      if (!event) return
      const { keeper: changed } = event
      const waiting = !data || outstanding?.length || (data.partial && !data.branches.length)
      if ((changed !== keeper || !waiting) && !outstanding?.some(b => b.peer === changed)) return
      const signal = parseKeeperLiveObserverEvent(raw, changed)
      if (signal?.kind === 'turn_succeeded' || signal?.kind === 'chat_appended'
        || (signal?.kind === 'waiting_changed' && signal.queueChanged)) request()
    })
    const reconnect = subscribeObserverReconnect(request)
    const resync = subscribeObserverResync(request)
    return () => { frames(); reconnect(); resync() }
  }, [keeper, data, refresh, followApproval])

  const answered = data !== null || read.received || read.error !== null
  useEffect(() => {
    if (!answered) return
    closeOthers(source, new Set([
      ...data?.branches.filter(b => b.relation === 'DISPATCHED').map(b => replyKey(source, b)) ?? [],
      ...handoff?.turns.map(hit => turnScope(source) + hit.turnRef) ?? [],
    ]))
  }, [answered, source, data, handoff])

  if (!answered) return html`<span role="status">위임 기록 확인 중…</span>`
  const sent = data?.branches.filter(b => b.relation === 'DISPATCHED') ?? []
  const follow = followApproval && (!handoff || handoff.pending || handoff.turns.length > 0)
  const empty = data && !data.partial && sent.length === 0
  if (empty && !follow && !successor) return null
  return html`
    <div className="kp-delegation-row">
      <strong>${successor ? '후속 턴의 위임' : follow && sent.length === 0 ? '승인 후속 기록' : '위임 결과'}</strong>
      ${!data ? html`<span role="alert">기록을 확인할 수 없습니다.</span>`
        : data.partial && html`<span role="status">일부 기록을 확인할 수 없습니다.</span>`}
      ${successor && empty && html`<span role="status">이 턴에서 새로 맡긴 작업은 없습니다.</span>`}
      <button type="button" className="btn-ghost kp-toggle-btn" disabled=${read.loading}
        onClick=${refresh}>${successor ? '후속 턴 새로고침' : '위임 기록 새로고침'}</button>
    </div>
    ${sent.length > 0 && html`
      <ul className="kp-delegation-list" aria-label="위임한 작업">
        ${sent.map(branch => html`<${Dispatch}
          key=${JSON.stringify([branch.peer, branch.operationRef, branch.execution?.turnRef])}
          branch=${branch} source=${source} />`)}
      </ul>
    `}
    ${data && follow && html`
      ${!handoff ? html`<span role="alert">승인 후속 기록을 확인할 수 없습니다.</span>` : html`
        ${handoff.pending && html`<span role="status">후속 턴을 확인하지 못한 승인 요청이 있습니다. 승인 처리 후 위임 기록을 새로고침하세요.</span>`}
        ${handoff.turns.length > 0 && html`<div>승인 요청에 대한 결정을 받은 턴</div>`}
        ${handoff.turns.map(hit => html`<${ApprovalTurn} key=${hit.turnRef} turn=${hit.turnRef} source=${source} />`)}
      `}
    `}
  `
}

/** Opening an old conversation does not scan every historical delegation. */
export function KeeperChatDelegations({ source }: { readonly source: DelegationSource }) {
  const anchor = useRef<HTMLDivElement>(null)
  const seenKey = `delegation:seen:${JSON.stringify([source.epoch, source.keeper, source.turn, Boolean(source.followApproval)])}`
  const defaultSeen = typeof IntersectionObserver !== 'function'
  const [localSeen, setLocalSeen] = useState(defaultSeen)
  const seen = source.expansion ? (source.expansion.details[seenKey] ?? defaultSeen) : localSeen
  const markSeen = useCallback(() => {
    if (source.expansion) source.expansion.setDetail(seenKey, true)
    else setLocalSeen(true)
  }, [seenKey, source.expansion])
  useEffect(() => {
    if (seen || !anchor.current || typeof IntersectionObserver !== 'function') return
    const observer = new IntersectionObserver(entries => {
      if (entries.some(entry => entry.isIntersecting)) markSeen()
    })
    observer.observe(anchor.current)
    return () => {
      if (typeof observer.disconnect === 'function') observer.disconnect()
    }
  }, [seen, markSeen])
  return html`<div ref=${anchor} className="kp-chat-delegations">
    ${seen && html`<${Evidence}
      key=${JSON.stringify([source.epoch, source.keeper, source.turn, source.followApproval])}
      source=${source} />`}
  </div>`
}
