import { html } from '../../lib/html'
import { useMemo, useState, type MouseEvent as ReactMouseEvent } from 'react'
import { TIME_WINDOWS, type TimeWindow } from '../../core/time-window'
import { PERIOD_WORDS, PeriodSwitch } from '../../components/common/period-switch'
import { currentUiLang } from '../../lib/copy'
import { SettingsLink } from '../settings/settings-link'
import { labelForWorldEdgeKind } from './memory-graph-model'
import { WorldMemoryHistoryCoverage } from './world-memory-chronology'
import { WORLD_MEMORY_CHANGE_LABELS, type WorldMemoryChronicleEvent, type WorldMemoryChronology } from './world-memory-chronology-model'
import { hasPartialWorldHistory, type WorldClaimRow, type WorldDiffViewModel } from './types'
import './world-memory-reading.css'

const LENSES = [
  ['recent', '최근 변화'], ['changed', '변화가 잦은 기억'], ['participants', '현재 참여 Keeper순'],
] as const
type Lens = typeof LENSES[number][0]
const dateStyle = { dateStyle: 'medium', timeStyle: 'short' } as const
const recordDates = { ko: new Intl.DateTimeFormat('ko', dateStyle), en: new Intl.DateTimeFormat('en', dateStyle) }
const PAGE_SIZE = 8

interface Memory {
  key: string
  claim?: WorldClaimRow
  participants: readonly string[]
  changes: WorldMemoryChronicleEvent[]
  revisions: number
}

function isRevision(event: WorldMemoryChronicleEvent) {
  return event.kind === 'updated' || event.kind === 'edge_added' || event.kind === 'retracted'
    || event.kind === 'claim_joined' || event.kind === 'claim_shrank'
}

function collectMemories(claims: readonly WorldClaimRow[], participation: ReadonlyMap<string, ReadonlySet<string>> | undefined,
  chronology: WorldMemoryChronology | null) {
  const groups = new Map<string, Memory>()
  let unresolvedRelations = 0
  function group(key: string) {
    const existing = groups.get(key)
    if (existing) return existing
    const memory: Memory = { key, participants: [], changes: [], revisions: 0 }
    groups.set(key, memory)
    return memory
  }
  for (const claim of claims) {
    const memory = group('claim:' + claim.claimId)
    memory.claim = claim
    memory.participants = [...(participation?.get(claim.claimId) ?? [])]
  }
  for (const event of chronology?.events ?? []) {
    if (event.kind === 'index_upserted' || event.kind === 'digest_committed') continue
    if (event.kind === 'edge_added' && (!event.relation || !event.currentClaimId)) {
      unresolvedRelations++
      continue
    }
    const id = event.currentClaimId ?? event.recordedClaimId ?? null
    // A legacy conflict change can carry a fact_id for the conflict itself.
    // Read unidentified text as a single record, never as a claim with that id.
    if (id === null && (event.factId !== null || !event.claimLabel)) continue
    const memory = group(id === null ? 'event:' + event.key : 'claim:' + id)
    memory.changes.push(event)
    if (isRevision(event)) memory.revisions++
  }
  return { memories: [...groups.values()], unresolvedRelations }
}

function latestFirst(a: Memory, b: Memory) {
  const x = a.changes[0]
  const y = b.changes[0]
  return (y?.timestampSec ?? -Infinity) - (x?.timestampSec ?? -Infinity)
    || (y?.seq ?? -1) - (x?.seq ?? -1) || a.key.localeCompare(b.key)
}

function RecordText({ event, heading }: { event: WorldMemoryChronicleEvent; heading: string }) {
  const when = event.timestampSec === null ? null : new Date(event.timestampSec * 1000)
  const statement = event.claimLabel ?? event.summary
  return html`<div className="wm-reading-record">
    <p className="wm-reading-meta">
      ${when ? html`<time dateTime=${when.toISOString()}>${recordDates[currentUiLang()].format(when)}</time>` : '시각 미상'} · ${event.relation ? labelForWorldEdgeKind(event.relation.kind) : WORLD_MEMORY_CHANGE_LABELS[event.kind]}
      ${event.authorKeeper && html` · ${event.authorKeeper}`}
    </p>
    ${event.previousClaimText && html`<p><span>이전</span> ${event.previousClaimText}</p>`}
    ${statement && statement !== heading && html`<p><span>기록된 문장</span> ${statement}</p>`}
    ${event.relation && html`<p><span>연결된 기억</span> ${event.relation.sourceTitle} ${event.relation.kind === 'contradicts' ? '↔' : '→'} ${event.relation.resultTitle}</p>
      ${event.relation.reason && html`<p><span>기록된 사유</span> ${event.relation.reason}</p>`}`}
  </div>`
}

type ReadStatus = 'ready' | 'loading' | 'failed' | 'unavailable'
const EMPTY_CLAIMS: readonly WorldClaimRow[] = []

export function WorldMemoryReading(props: {
  claims: readonly WorldClaimRow[] | undefined
  participation: ReadonlyMap<string, ReadonlySet<string>> | undefined
  chronology: WorldMemoryChronology | null
  diff: WorldDiffViewModel | null
  window: TimeWindow
  historyStatus: ReadStatus
  currentStatus: ReadStatus
  onDive: (button: HTMLButtonElement, claim?: WorldClaimRow, event?: WorldMemoryChronicleEvent) => void
}) {
  const [lens, setLens] = useState<Lens>('recent')
  const [position, setPosition] = useState({ window: props.window, page: 0 })
  const [expanded, setExpanded] = useState<string | null>(null)
  const { memories, unresolvedRelations } = useMemo(() => collectMemories(props.claims ?? EMPTY_CLAIMS, props.participation, props.chronology),
    [props.claims, props.participation, props.chronology])
  // A quiet period can still have current, widely shared memories.
  const currentFallback = lens === 'recent' && !!props.claims?.length && memories.every(row => row.changes.length === 0)
  const ranking = currentFallback ? 'participants' : lens
  const rows = useMemo(() => {
    switch (ranking) {
      case 'recent': return memories.filter(row => row.changes.length > 0).sort(latestFirst)
      case 'changed': return memories.filter(row => row.revisions > 0).sort((a, b) => b.revisions - a.revisions || latestFirst(a, b))
      case 'participants': return memories.filter(row => row.claim).sort((a, b) => b.participants.length - a.participants.length || latestFirst(a, b))
    }
  }, [memories, ranking])
  const pages = Math.ceil(rows.length / PAGE_SIZE)
  const page = position.window === props.window ? Math.min(position.page, Math.max(0, pages - 1)) : 0
  const start = page * PAGE_SIZE
  const status = lens === 'participants' ? props.currentStatus : props.historyStatus
  const coverage = props.diff?.historyCoverage
  const partial = hasPartialWorldHistory(coverage) || unresolvedRelations > 0
  const subject = lens === 'participants' ? '현재 공유된 기억' : '이 기간의 변경 기록'
  function setPage(next: number) {
    setPosition({ window: props.window, page: next })
    setExpanded(null)
  }
  return html`<section className="kn-section wc-chronology wm-reading" aria-label="공유 기억 읽기">
    <div className="wc-controls">
      <div className="kn-chips" role="group" aria-label="기억 정렬">
        ${LENSES.map(([id, label]) => html`
          <button key=${id} type="button" className="btn-ghost btn-sm" aria-pressed=${lens === id}
            onClick=${() => { setLens(id); setPage(0) }}>${label}</button>`)}
      </div>
      <${PeriodSwitch} choices=${TIME_WINDOWS} of="바뀐 기억" />
      <div className="kn-actions">
        <${SettingsLink} page="memory" className="btn-ghost" />
        <button type="button" className="btn-ghost" onClick=${(e: ReactMouseEvent) => props.onDive(e.currentTarget as HTMLButtonElement)}>관계와 상세</button>
      </div>
    </div>
    ${lens !== 'participants' && status === 'ready' && html`<${WorldMemoryHistoryCoverage} coverage=${coverage} />`}
    ${lens !== 'participants' && unresolvedRelations > 0 && html`<p className="wc-coverage">이 기간의 공개 관계 추가 ${unresolvedRelations}건은 연결된 기억의 원문을 확인할 수 없습니다.</p>`}
    ${status !== 'ready' && html`<p className="wc-empty" role="status">${subject}${status === 'loading' ? '을 불러오는 중입니다.'
      : status === 'failed' ? '을 불러오지 못했습니다.' : '을 확인할 수 없습니다.'}</p>`}
    ${currentFallback && html`<h2>현재 공유된 기억 · 참여 Keeper순</h2>`}
    ${status === 'ready' && (rows.length === 0 || currentFallback) && html`<p className="wc-empty" role="status">${lens === 'participants' ? '현재 조회된 공유 기억이 없습니다.'
        : partial ? '확인 가능한 변경 기록에서 이 조건에 맞는 기억을 찾지 못했습니다.'
        : lens === 'changed' ? '조회한 기간에 기억의 수정, 지지 변화, 철회 또는 공개 관계 추가가 없습니다.' : '조회한 기간의 기록에 공유 기억의 변화가 없습니다.'}</p>`}
    ${rows.length > 0 && html`<ol className="wm-reading-list">
        ${rows.slice(start, start + PAGE_SIZE).map(row => {
          const event = ranking === 'changed' ? row.changes.find(isRevision) : row.changes[0]
          const heading = (ranking === 'participants' || event?.kind === 'edge_added' ? row.claim?.claim : event?.claimLabel)
            || row.claim?.claim || event?.summary || '기억 본문 미기록'
          return html`<li key=${row.key}>
            <h2>${heading}</h2>
            ${ranking === 'participants' ? html`<p className="wm-reading-meta">${row.participants.length
              ? '현재 참여 ' + row.participants.length + '명 · ' + row.participants.join(', ') : '참여 Keeper 미기록'}</p>`
              : event && html`<${RecordText} event=${event} heading=${heading} />`}
            ${ranking === 'changed' && html`<p className="wm-reading-meta">이 기간에 기록된 변화 ${row.revisions}건</p>`}
            <div className="wm-reading-actions">
              ${event && ranking !== 'participants' && html`<button type="button" className="wc-link"
                onClick=${(e: ReactMouseEvent) => props.onDive(e.currentTarget as HTMLButtonElement, undefined, event)}>변경 원문</button>`}
              ${row.changes.length > 0 && (ranking === 'participants' || row.changes.length > 1) && html`<button type="button" className="wc-link"
                aria-expanded=${expanded === row.key} onClick=${() => setExpanded(expanded === row.key ? null : row.key)}>
                ${PERIOD_WORDS[props.window]} 기록 ${row.changes.length}건</button>`}
              ${row.claim && html`<button type="button" className="wc-link"
                onClick=${(e: ReactMouseEvent) => props.onDive(e.currentTarget as HTMLButtonElement, row.claim, ranking === 'participants' ? undefined : event)}>이 기억의 관계</button>`}
            </div>
            ${expanded === row.key && html`<ol className="wm-reading-history">
              ${row.changes.filter(change => ranking === 'participants' || change !== event).map(change => html`<li key=${change.key}>
                <${RecordText} event=${change} heading="" />
                <button type="button" className="wc-link" onClick=${(e: ReactMouseEvent) =>
                  props.onDive(e.currentTarget as HTMLButtonElement, undefined, change)}>변경 원문</button></li>`)}
            </ol>`}
          </li>`
        })}
      </ol>`}
    ${pages > 1 && html`<div className="wc-pagination" role="group" aria-label="기억 목록 페이지">
      <span>${start + 1}–${Math.min(start + PAGE_SIZE, rows.length)} / ${rows.length}</span>
      <button type="button" disabled=${page === 0} onClick=${() => setPage(page - 1)}>이전</button>
      <button type="button" disabled=${page + 1 >= pages} onClick=${() => setPage(page + 1)}>다음</button>
    </div>`}
  </section>`
}
