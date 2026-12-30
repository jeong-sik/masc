import { useCallback, useEffect, useRef, useState } from 'react'
import { fetchDelegatedReply, type DelegatedReply } from '../../api/keeper-chat-delegation-reply'
import { fetchTurnCollaboration, type CollaborationBranch } from '../../api/keeper-turn-collaboration'
import { subscribeObserverFrames, subscribeObserverReconnect, subscribeObserverResync } from '../../core/observer'
import { html } from '../../lib/html'
import { ok } from '../../lib/result'
import type { ParsedTranscriptEntry } from './chat-blocks'
import { canShowEvidence } from './chat-message-visibility'
import { keeperEvent, parseKeeperLiveObserverEvent } from './keeper-observer-events'
import { useKeeperRead } from './keeper-read'
import type { ChatTranscriptEntry } from './types'

/** Select reads, never infer a dispatch. The tool row and the eventual
 * assistant row can have different delivery keys across an approval.
 * An autonomous turn exists only on the optional internal transcript.
 * Its canonical tool steps already carry execution identities. */
export function delegationAnchors(
  direct: readonly ChatTranscriptEntry[], visible: readonly ParsedTranscriptEntry[], canRead: boolean,
): ReadonlySet<string> {
  const ids = new Set<string>()
  if (!canRead) return ids
  const turns = new Set<string>()
  for (const row of direct) {
    if (row.turnRef && !row.autonomousTurn && row.role === 'tool' && row.toolName === 'masc_keeper_delegate') {
      turns.add(row.turnRef)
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
      ids.add(msg.id)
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
  readonly openTurn: (turn: string) => void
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
  const [expanded, expand] = useState(false)
  const [label, tone] = phases[branch.state]
  const { peer, operationRef, execution, returns } = branch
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

function Evidence({ source }: { readonly source: DelegationSource }) {
  const { keeper, turn } = source
  const read = useKeeperRead(useCallback(async (signal: AbortSignal) =>
    ok(await fetchTurnCollaboration(keeper, turn, signal)), [keeper, turn]), false, true, { retainOnError: false })
  const { data, refresh } = read
  useEffect(() => {
    const outstanding = data?.branches.filter(b => b.relation === 'DISPATCHED'
      && (awaitingReturn(b) || b.state === 'QUEUED' || b.state === 'RUNNING'
        || b.state === 'UNKNOWN' || (b.state === 'SUCCEEDED' && !b.execution)))
    const request = () => { void refresh() }
    const frames = subscribeObserverFrames(({ data: raw }) => {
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
  }, [keeper, data, refresh])

  if (!data && !read.received && read.error === null) return html`<span role="status">위임 기록 확인 중…</span>`
  const sent = data?.branches.filter(b => b.relation === 'DISPATCHED') ?? []
  if (data && !data.partial && sent.length === 0) return null
  return html`
    <div className="kp-delegation-row">
      <strong>위임 결과</strong>
      ${!data ? html`<span role="alert">기록을 확인할 수 없습니다.</span>`
        : data.partial && html`<span role="status">일부 기록을 확인할 수 없습니다.</span>`}
      <button type="button" className="btn-ghost kp-toggle-btn" disabled=${read.loading}
        onClick=${refresh}>위임 기록 새로고침</button>
    </div>
    ${sent.length > 0 && html`
      <ul className="kp-delegation-list" aria-label="위임한 작업">
        ${sent.map(branch => html`<${Dispatch}
          key=${JSON.stringify([branch.peer, branch.operationRef, branch.execution?.turnRef])}
          branch=${branch} source=${source} />`)}
      </ul>
    `}
  `
}

/** Opening an old conversation does not scan every historical delegation. */
export function KeeperChatDelegations({ source }: { readonly source: DelegationSource }) {
  const anchor = useRef<HTMLDivElement>(null)
  const [seen, setSeen] = useState(() => typeof IntersectionObserver !== 'function')
  useEffect(() => {
    if (seen || !anchor.current) return
    const observer = new IntersectionObserver(entries => {
      if (entries.some(entry => entry.isIntersecting)) setSeen(true)
    })
    observer.observe(anchor.current)
    return () => observer.disconnect()
  }, [seen])
  return html`<div ref=${anchor} className="kp-chat-delegations">
    ${seen && html`<${Evidence} key=${JSON.stringify([source.epoch, source.keeper, source.turn])} source=${source} />`}
  </div>`
}
