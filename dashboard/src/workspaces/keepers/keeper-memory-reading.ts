import { memoryInstant } from '../knowledge/memory-time'
import { html } from '../../lib/html'
import {
  Fragment,
  createContext,
  useCallback,
  useContext,
  useLayoutEffect,
  useMemo,
  useState,
  type SyntheticEvent,
} from 'react'
import { type ApiError } from '../../core/transport'
import { currentUiLang } from '../../lib/copy'
import type { Result } from '../../lib/result'
import {
  fetchKeeperTurnTranscriptRelay,
  type TurnTranscriptLine,
} from '../../api/dashboard-turn-records'
import { boardMemorySourceHref, labelForActivityKind, type KeeperGraphEvent } from '../knowledge/memory-graph-model'
import { KeeperReadNotice, useKeeperRead } from './keeper-read'
import { fetchKeeperPromptCaptureApi } from './keeper-prompt-api'
import type { KeeperMemoryFactsGraphData, KeeperMemoryJournalGraphData, RichOrdinaryMemoryFact } from './keeper-memory-graph-data'
import type { PromptCaptureIndexBlock, PromptCaptureIndexEntry, PromptCaptureIndexPage } from './prompt-capture-wire'
import { blockActionLabel } from './prompt-cache-reading'
import { memoryReadingRows, orderMemoryRows, type MemoryDelivery, type MemoryReadingOrder } from './keeper-memory-reading-model'
import { MemoryTurnTools } from './keeper-memory-turn-tools'
import './keeper-memory-reading.css'

function fetchTranscript(keeper: string, turnRef: string, signal: AbortSignal) {
  return fetchKeeperTurnTranscriptRelay(keeper, turnRef, signal)
}

function isRecallBlock(block: PromptCaptureIndexBlock) {
  return block.id === 'memory_os_recall' || block.id === 'recalled_memory'
}

async function fetchMemoryBlocks(keeper: string, turnRef: string, signal: AbortSignal) {
  const result = await fetchKeeperPromptCaptureApi(keeper, turnRef, signal)
  if (!result.ok) return result
  const { captured_at, blocks } = result.value
  return { ok: true as const, value: { captured_at, blocks: blocks.filter(isRecallBlock) } }
}

// The open Keeper and its capture-index observation own the reads. Moving
// between facts sharing a turn can reuse a pending or successful read. A new
// observation rereads even a previously empty transcript. Failures can retry.
function sceneReads(keeper: string) {
  function memo<T>(fetch: (keeper: string, ref: string, signal: AbortSignal) => Promise<Result<T, ApiError>>) {
    const reads = new Map<string, Promise<Result<T, ApiError>>>()
    let pending: { ref: string; controller: AbortController } | null = null
    function cancel() {
      if (!pending) return
      reads.delete(pending.ref)
      pending.controller.abort()
      pending = null
    }
    function read(ref: string) {
      if (pending && pending.ref !== ref) cancel()
      const prior = reads.get(ref)
      if (prior) return prior
      const request = { ref, controller: new AbortController() }
      pending = request
      const response = fetch(keeper, ref, request.controller.signal)
      reads.set(ref, response)
      function settle(ok: boolean) {
        if (pending !== request) return
        pending = null
        if (!ok) reads.delete(ref)
      }
      void response.then(result => settle(result.ok), () => settle(false))
      return response
    }
    return { read, cancel }
  }
  const transcript = memo(fetchTranscript)
  const blocks = memo(fetchMemoryBlocks)
  return { transcript: transcript.read, blocks: blocks.read, cancel: () => { transcript.cancel(); blocks.cancel() } }
}
const SceneReads = createContext<ReturnType<typeof sceneReads> | null>(null)

function CapturedMemoryText({ keeper, turn }: { keeper: string; turn: PromptCaptureIndexEntry }) {
  const turnRef = turn.turn_ref
  const scope = useContext(SceneReads)
  const read = useKeeperRead(useCallback((signal: AbortSignal) =>
    scope ? scope.blocks(turnRef) : fetchMemoryBlocks(keeper, turnRef, signal), [scope, keeper, turnRef]))
  // A retry can replace a capture under the same turn reference. Never
  // label the replacement with the facts or delivery from an older index.
  const blocks = read.data?.blocks ?? []
  const listed = turn.blocks.filter(isRecallBlock)
  const same = read.data?.captured_at === turn.captured_at && blocks.length === listed.length
    && blocks.every((b, i) => {
      const index = listed[i]
      return index && b.id === index.id && b.sha256 === index.sha256 && b.bytes === index.bytes && b.destination === index.destination
    })
  return html`<div>
    <${KeeperReadNotice} label="이 턴의 기억 조립본" read=${read} />
    ${read.received && (!same ? html`<p role="status" aria-label="기억 조립본 불일치">목록과 같은 시점의 기억을 확인할 수 없습니다. 기억 목록을 새로고침하세요.</p>`
      : !blocks.length ? html`<p>캡처에 기억 본문 블록이 없습니다.</p>`
        : blocks.map(block => html`<pre key=${block.id}>${block.text}</pre>`))}
  </div>`
}

function recordedTime(seconds: number | undefined) {
  const instant = memoryInstant(seconds)
  return instant === null ? '시각 미상'
    : html`<time dateTime=${new Date(instant * 1000).toISOString()}>${memoryDate(instant)}</time>`
}

function TurnScene({ keeper, turn, canReadChat, memoryId, fact }: {
  keeper: string; turn: PromptCaptureIndexEntry; canReadChat: boolean; memoryId?: string; fact?: RichOrdinaryMemoryFact | null
}) {
  const [full, setFull] = useState(false)
  const [inputOpen, setInputOpen] = useState(false)
  const ref = turn.turn_ref
  const scope = useContext(SceneReads)
  const read = useKeeperRead(useCallback((signal: AbortSignal) =>
    scope ? scope.transcript(ref) : fetchTranscript(keeper, ref, signal), [scope, keeper, ref]), false, canReadChat)
  const utterances = canReadChat && read.received && read.data ? [...read.data.user, ...read.data.assistant].sort((a, b) => a.ts - b.ts) : []
  const firstUser = utterances.find(line => line.role === 'user')
  const lastReply = utterances.filter(line => line.role !== 'user').at(-1)
  const visible = full ? utterances : utterances.filter(line => line === firstUser || line === lastReply)
  const speaker = (line: TurnTranscriptLine) =>
    line.role === 'user' ? '사용자' : line.role === 'request_failure' ? '요청 실패' : keeper
  const captured = memoryInstant(turn.captured_at)
  const latest = memoryInstant(fact?.last_seen)
  const later = captured !== null && latest !== null && latest > captured
  return html`<section className="km-scene" aria-label=${`${turn.absolute_turn}턴의 대화`}>
    <details className="km-times">
      <summary>기록 시각${later && html`<span>최근 기록이 이 턴의 조립 시각보다 늦습니다.</span>`}</summary>
      <dl>
        <dt>턴 조립</dt><dd>${recordedTime(turn.captured_at)}</dd>
        ${fact && html`<${Fragment}><dt>현재 기억의 첫 기록</dt><dd>${recordedTime(fact.first_seen)}</dd>
          <dt>현재 기억의 최근 기록</dt><dd>${recordedTime(fact.last_seen)}</dd><//>`}
        ${visible.map((line, i) => html`<${Fragment} key=${i}>
          <dt>${speaker(line)}${full && ` · ${i + 1}`}</dt>
          <dd>${recordedTime(line.ts)}</dd>
        <//>`)}
      </dl>
      ${fact && html`<p className="kp-roster-sub">기억은 나중에 저장되거나 이전 기록의 시각을 이어받을 수 있습니다. 사건 시점은 원문에서 확인하세요.</p>`}
    </details>
    ${canReadChat && html`<${KeeperReadNotice} label="턴 발화" read=${read} />`}
    ${canReadChat && read.received && !utterances.length && html`<p className="kp-roster-sub">이 턴에 연결된 발화 원문이 없습니다.</p>`}
    ${visible.map((line, i) => html`<div key=${i} className="km-line">
      <span>${speaker(line)}</span>
      <p className=${full ? '' : 'km-excerpt'}>${line.content}</p>
    </div>`)}
    <div className="km-actions">
      ${utterances.length > 0 && html`<button type="button" className="btn-ghost" aria-expanded=${full}
        onClick=${() => setFull(!full)}>${full ? '발화 접기' : `${turn.absolute_turn}턴 발화 원문`}</button>`}
      ${canReadChat && html`<button type="button" className="btn-ghost" aria-expanded=${inputOpen}
        onClick=${() => setInputOpen(!inputOpen)}>${inputOpen ? '조립본 접기' : '기억 조립본 보기'}</button>`}
      ${canReadChat && html`<${MemoryTurnTools} key=${JSON.stringify([keeper, ref, turn.captured_at])}
        keeper=${keeper} turnRef=${ref} memoryId=${memoryId} />`}
    </div>
    ${inputOpen && canReadChat && html`<${CapturedMemoryText} keeper=${keeper} turn=${turn} />`}
  </section>`
}

function memoryDate(seconds: number): string {
  const instant = memoryInstant(seconds)
  return instant === null ? '시각 미상' : new Date(instant * 1000).toLocaleString(currentUiLang())
}

function ChangeEvidence({ event }: { event: KeeperGraphEvent }) {
  return html`<div className="km-scene">
    <span className="kp-roster-sub">${labelForActivityKind(event.kind)} · 개정 ${event.revision}
      ${memoryInstant(event.recordedAt) !== null && ` · ${memoryDate(event.recordedAt)}`}</span>
    ${event.before.map(ref => ref.claim && html`<div className="km-line" key=${ref.memoryId}><span>이전</span><p>${ref.claim}</p></div>`)}
    ${event.after.map(ref => ref.claim && html`<div className="km-line" key=${ref.memoryId}><span>이후</span><p>${ref.claim}</p></div>`)}
    ${event.reason && html`<p>${event.reason}</p>`}
  </div>`
}

function FallbackTurnBrowser({ keeper, turns, canReadChat }: {
  keeper: string; turns: readonly PromptCaptureIndexEntry[]; canReadChat: boolean
}) {
  const [ref, setRef] = useState<string | null>(null)
  const turn = turns.find(candidate => candidate.turn_ref === ref) ?? turns[0]
  if (!turn) return null
  return html`<label className="km-turn">캡처 원문
      <select aria-label="기억별 연결 없이 볼 턴" value=${turn.turn_ref}
        onChange=${(e: SyntheticEvent) => setRef((e.currentTarget as HTMLSelectElement).value)}>
        ${turns.map(t => html`<option key=${t.turn_ref} value=${t.turn_ref}>
          ${t.absolute_turn}턴 · ${memoryDate(t.captured_at)}
        </option>`)}
      </select></label>
    <${TurnScene} key=${turn.turn_ref} keeper=${keeper} turn=${turn} canReadChat=${canReadChat} />`
}

const deliveryLabels = { ...blockActionLabel, unknown: '전달 미확인' } as const
const deliveryOrder = ['whole', 'partial', 'held', 'unknown'] as const satisfies readonly MemoryDelivery[]

function DeliveryFilter({ counts, selected, select }: {
  counts: Readonly<Record<MemoryDelivery, number>>
  selected: MemoryDelivery | null
  select: (value: MemoryDelivery | null) => void
}) {
  const total = deliveryOrder.reduce((n, action) => n + counts[action], 0)
  if (!total && !selected) return null
  return html`<div className="km-delivery">
    <p>일반 기억 묶음 · ${total}턴 <span className="kp-roster-sub">답변에 미친 영향은 알 수 없습니다.</span></p>
    <div className="km-actions" role="group" aria-label="일반 기억 묶음 전달 방식">
      ${deliveryOrder.map(action => (counts[action] > 0 || action === selected) && html`
        <button key=${action} type="button" className="btn-ghost" data-delivery=${action}
          aria-pressed=${action === selected} onClick=${() => select(action === selected ? null : action)}>
          ${deliveryLabels[action]} ${counts[action]}턴
        </button>`)}
      ${selected && html`<button type="button" className="btn-ghost" onClick=${() => select(null)}>필터 해제</button>`}
    </div>
  </div>`
}

type Row = ReturnType<typeof memoryReadingRows>['rows'][number]
const PAGE_SIZE = 6

function pageStart(offset: number, count: number) {
  return Math.min(offset, Math.max(0, Math.floor((count - 1) / PAGE_SIZE) * PAGE_SIZE))
}

function MemoryPager({ label, start, count, move }: {
  label: string; start: number; count: number; move: (offset: number) => void
}) {
  if (count <= PAGE_SIZE) return null
  return html`<nav className="km-actions" aria-label=${label}>
    <button type="button" className="btn-ghost" disabled=${start === 0} onClick=${() => move(start - PAGE_SIZE)}>이전</button>
    <span>${start + 1}–${Math.min(start + PAGE_SIZE, count)} / ${count}</span>
    <button type="button" className="btn-ghost" disabled=${start + PAGE_SIZE >= count} onClick=${() => move(start + PAGE_SIZE)}>다음</button>
  </nav>`
}

function StoredMatches({ rows, bySearch, dive }: {
  rows: readonly RichOrdinaryMemoryFact[]; bySearch: boolean; dive: (id: string) => void
}) {
  const [offset, move] = useState(0)
  const start = pageStart(offset, rows.length)
  return html`<div>
    ${rows.slice(start, start + PAGE_SIZE).map(fact => html`<div className="km-item" key=${fact.memory_id}>
      <button type="button" className="km-claim" onClick=${() => dive(fact.memory_id)}>${fact.claim}</button>
      <div className="kp-roster-sub">${bySearch ? `누적 조회 ${fact.retrieved_count}회`
        : `사실 저장소 · 최근 기록 ${memoryDate(fact.last_seen)}`}</div>
    </div>`)}
    <${MemoryPager} label="저장된 기억 페이지" start=${start} count=${rows.length} move=${move} />
  </div>`
}

function ReadingList({ rows, currentIds, order, range, keeper, canReadChat, dive, correct }: {
  rows: Row[]; currentIds: ReadonlySet<string>; order: MemoryReadingOrder; range: number
  keeper: string; canReadChat: boolean; dive: (id: string) => void; correct: (fact: RichOrdinaryMemoryFact) => void
}) {
  const [position, setPosition] = useState({ range, offset: 0 })
  const [selectedId, select] = useState<string | null>(null)
  const [turnRef, selectTurn] = useState<string | null>(null)
  const selectedIndex = selectedId === null ? -1 : rows.findIndex(row => row.id === selectedId)
  const offset = position.range === range ? position.offset : 0
  const start = selectedIndex >= 0 ? Math.floor(selectedIndex / PAGE_SIZE) * PAGE_SIZE
    : selectedId !== null ? 0 : pageStart(offset, rows.length)
  const page = rows.slice(start, start + PAGE_SIZE)
  const selected = rows[selectedIndex] ?? page[0]
  const basis = selected?.fact?.basis
  const activeDerivations = useMemo(() => basis?.kind === 'derived'
    ? basis.derivations.filter(proof => proof.premiseIds.length > 0 && proof.premiseIds.every(id => currentIds.has(id))).length
    : null, [basis, currentIds])
  function move(next: number) {
    select(null)
    selectTurn(null)
    setPosition({ range, offset: next })
  }
  return html`<div>
    ${page.map(row => {
      const open = row === selected
      const { fact } = row
      const turns = order === 'search' ? row.appearances.filter(a => a.searches > 0) : row.appearances
      const observed = turns.find(a => a.turn.turn_ref === turnRef) ?? turns[0]
      const recent = observed?.turn
      const inlineCount = row.appearances.filter(a => a.delivery !== null).length
      const facts = []
      if (order !== 'changes' && inlineCount) facts.push(`조립본에 포함 ${inlineCount}턴`)
      if (order !== 'changes' && row.searches) facts.push(`검색 결과 ${row.searches}회`)
      if (order === 'changes') facts.push(`저널 변화 ${row.changes.length}회`)
      return html`<article key=${row.id} className="km-item">
        <button type="button" className="km-claim" aria-pressed=${open}
          onClick=${() => { select(row.id); selectTurn(null) }}>${row.claim ?? '현재 목록에 본문이 없는 기억'}</button>
        <div className="kp-roster-sub">${facts.join(' · ')}</div>
        ${open && html`
          ${order === 'changes' ? html`<${ChangeEvidence} event=${row.changes[0]} />
            ${row.changes.length > 1 && html`<details><summary>이전 변화 ${row.changes.length - 1}건</summary>
              ${row.changes.slice(1).map(event => html`<${ChangeEvidence} key=${event.identity} event=${event} />`)}
            </details>`}` : recent && html`
            <label className="km-turn">대화
              <select aria-label="기억이 등장한 턴" value=${recent.turn_ref}
                onChange=${(event: SyntheticEvent) => {
                  const ref = (event.currentTarget as HTMLSelectElement).value
                  select(row.id)
                  selectTurn(ref)
                }}>
                ${turns.map(a => html`<option key=${a.turn.turn_ref} value=${a.turn.turn_ref}>
                  ${a.turn.absolute_turn}턴 · ${[a.delivery && deliveryLabels[a.delivery], a.searches > 0 && `검색 ${a.searches}회`].filter(Boolean).join(' · ')}
                </option>`)}
              </select>
            </label>
            ${observed?.delivery === 'partial' && html`<p className="kp-roster-sub">묶음의 일부만 보냈습니다. 이 기억이 그 안에 있었는지는 알 수 없습니다.</p>`}
            ${observed?.delivery === 'held' && html`<p className="kp-roster-sub">이전 전달 기록이 있어 이번에는 이 묶음을 다시 보내지 않았습니다.</p>`}
            ${observed?.delivery === 'unknown' && html`<p className="kp-roster-sub">조립본에는 이 기억이 있습니다. 묶음의 전달 여부는 확인되지 않았습니다.</p>`}
            <${TurnScene} key=${recent.turn_ref} keeper=${keeper} turn=${recent} canReadChat=${canReadChat} memoryId=${row.id} fact=${fact} />`}
          ${activeDerivations !== null && html`<p className="kp-roster-sub">현재 전제가 모두 남은 근거 경로 ${activeDerivations}개</p>`}
          <div className="km-actions">
            ${row.fact?.basis.kind === 'observed_board' && html`<a href=${boardMemorySourceHref(row.fact.basis)}>
              ${row.fact.basis.commentId ? 'Board 댓글 열기' : 'Board 게시물 열기'}</a>`}
            ${row.fact && html`<button type="button" className="btn-ghost" onClick=${() => dive(row.id)}>이 기억의 관계 · Dive</button>`}
            ${fact && html`<button type="button" className="btn-ghost" onClick=${() => correct(fact)}>고치기</button>`}
          </div>
        `}
      </article>`
    })}
    <${MemoryPager} label="기억 페이지" start=${start} count=${rows.length} move=${move} />
  </div>`
}

export function KeeperMemoryReading({ keeper, facts, journal, captures, query, canReadChat, dive, correct }: {
  keeper: string; facts: KeeperMemoryFactsGraphData | null; journal: KeeperMemoryJournalGraphData | null
  captures: PromptCaptureIndexPage | null; query: string; canReadChat: boolean; dive: (id: string) => void
  correct: (fact: RichOrdinaryMemoryFact) => void
}) {
  const [range, setRange] = useState(10)
  const scope = useMemo(() => sceneReads(captures?.keeper ?? keeper), [keeper, captures])
  useLayoutEffect(() => {
    if (!canReadChat) scope.cancel()
    return () => scope.cancel()
  }, [scope, canReadChat])
  const [order, setOrder] = useState<MemoryReadingOrder>('recent')
  const [delivery, setDelivery] = useState<MemoryDelivery | null>(null)
  function chooseView(id: MemoryReadingOrder) {
    if (order === id) return
    setDelivery(null)
    setOrder(id)
  }
  const currentIds = useMemo(() => new Set(facts?.ordinary.state === 'present' ? facts.ordinary.facts.map(f => f.memory_id) : []), [facts])
  const turns = useMemo(() => captures?.entries.slice(0, range) ?? [], [captures, range])
  const { rows, counts } = useMemo(() => memoryReadingRows(facts?.ordinary.state === 'present' ? facts.ordinary.facts : [],
    turns, journal?.activity?.events ?? []), [facts, turns, journal])
  const { linked, stored } = useMemo(() => orderMemoryRows(rows, order, query, delivery), [rows, order, query, delivery])
  const unknown = turns.filter(t => t.ordinary_memory_ids == null).length
  const views = [['recent', '최근 대화'], ['search', '자주 찾은 기억'], ['changes', '바뀐 기억']] as const
  return html`<${SceneReads.Provider} value=${scope}><section className="kp-card km-reading" aria-label="기억과 대화">
    <div className="kp-card-head"><h3>기억과 대화</h3>
      ${order !== 'changes' && html`<div className="km-actions" role="group" aria-label="기억을 살펴볼 턴 범위">
        ${[10, 100].map(n => html`<button key=${n} type="button" className="btn-ghost" aria-pressed=${range === n}
          onClick=${() => setRange(n)}>최근 ${n}턴</button>`)}
      </div>`}
    </div>
    <div className="km-actions" role="group" aria-label="기억 보기">
      ${views.map(([id, label]) => html`<button key=${id} type="button" className="btn-ghost" aria-pressed=${id === order}
        onClick=${() => chooseView(id)}>${label}</button>`)}
    </div>
    ${order === 'changes' ? html`<p className="kp-roster-sub">${journal?.activity
      ? `최근 저널의 활동 ${journal.activity.events.length}건` : '기억 변화 기록을 확인할 수 없습니다.'}</p>`
      : html`<p className="kp-roster-sub">${captures ? `${turns.length}개 턴 캡처` : '턴 캡처 범위 미확인'}
        ${unknown > 0 && ` · 기억별 조립 기록이 없는 턴 ${unknown}개`}
        ${captures && captures.skipped_rows > 0 && ` · 읽지 못한 캡처 ${captures.skipped_rows}건`}
        ${facts?.searchHistory === 'partial' && ' · 일부 검색 기록만 포함'}
        ${facts?.searchHistory === 'absent' && ' · 검색 기록 없음'}
        ${(!facts?.searchHistory || facts.searchHistory === 'unavailable') && ' · 턴별 검색 기록 미확인'}
      </p>`}
    ${order === 'recent' && html`<${DeliveryFilter} counts=${counts} selected=${delivery} select=${setDelivery} />`}
    ${linked.length ? html`<${ReadingList} key=${JSON.stringify([keeper, order, query, delivery])}
      rows=${linked} currentIds=${currentIds} keeper=${keeper} order=${order} range=${range} canReadChat=${canReadChat} dive=${dive} correct=${correct} />`
      : html`<p>${order === 'changes' ? '표시할 기억 변화가 없습니다.' : '이 범위에서 연결이 확인된 기억이 없습니다.'}</p>`}
    ${stored.length > 0 && html`
      <h4>${order === 'search' ? '이 범위에서 조회한 턴을 확인할 수 없는 기억' : '이 범위에서 대화를 확인할 수 없는 저장 기록'}</h4>
      ${order === 'search' && facts && (facts.events_read_error || facts.events_unreadable_lines > 0)
        && html`<p className="kp-roster-sub">읽을 수 있었던 조회 기록만 집계했습니다.</p>`}
      <${StoredMatches} key=${JSON.stringify([keeper, order, query, range])}
        rows=${stored} bySearch=${order === 'search'} dive=${dive} />`}
    ${!linked.length && order === 'recent' && !delivery && turns.length > 0 && !query.trim() && html`
      <${FallbackTurnBrowser} keeper=${keeper} turns=${turns} canReadChat=${canReadChat} />`}
  </section><//>`
}
