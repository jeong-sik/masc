import { useMemo, useRef, useState, type ChangeEvent, type KeyboardEvent } from 'react'
import { PERIOD_WORDS, PeriodSwitch } from '../../../components/common/period-switch'
import { TIME_WINDOWS, timeWindow } from '../../../core/time-window'
import { TASK_STATUS_COPY } from '../../../lib/copy'
import { formatTimestampKo } from '../../../lib/format-time'
import { html } from '../../../lib/html'
import { isDismissEscape } from '../../../lib/keyboard'
import { matchesSearchQuery } from '../../../lib/shortcut-search'
import { labelForWorldEdgeKind } from '../memory-graph-model'
import { goalPhaseLabel } from '../../work/types'
import { choose, namesFor, report, type View } from './map'
import { findFocus, laterChange } from './narration'
import { relatedMemory } from './current-memory'
import { observedChanges, participants, PLACES, PLACES_IN_ORDER, trail, type RecordView } from './scene'

const PAGE = 8

function timestamp(row: RecordView) {
  return row.at === null ? null : html`<time>${formatTimestampKo(row.at / 1000)}</time>`
}

/** The priority-sorted first Goal does not represent the state of the room.
 * Show the distribution directly, even without a model or an admin session. */
function WorkStates({ records }: { records: readonly RecordView[] }) {
  const totals = new Map<string, { label: string; count: number }>()
  for (const record of records) {
    if (record.place !== 'task' && record.place !== 'goal') continue
    const current = totals.get(record.state)
    if (current) current.count++
    else totals.set(record.state, {
      label: record.place === 'task' ? TASK_STATUS_COPY[record.state].ko : goalPhaseLabel(record.state),
      count: 1,
    })
  }
  return Array.from(totals.values(), ({ label, count }) => `${label} ${count}건`).join(' · ')
}

function Digest({ scene, select }: View) {
  return html`<section aria-label="현재 장면">
    <div className="wl-flex"><h2>지금 이곳에서</h2><small>장소를 누르면 기록을 따라갑니다</small></div>
    <ul className="wl-digest">${PLACES_IN_ORDER.map(place => {
      const district = scene[place]
      const row = district.records[0]
      const work = row && place === 'turn' ? trail(scene, row).slice(1) : []
      return html`<li key=${place}>
        <button type="button" onClick=${() => select({ place, key: null })}>
          <small>${PLACES[place]}</small>
          <span>${row && (place === 'task' || place === 'goal') ? html`<${WorkStates} records=${district.records} />`
            : row ? html`<b>${row.title}</b> · ${row.line}
            ${work.length > 0 && ` · ${work.map(item => item.title).join(' → ')}`}` : report(district, place)}</span>
          ${row && place !== 'task' && timestamp(row)}
        </button>
        ${district.note && html`<small>${district.note}</small>`}
      </li>`
    })}</ul>
    <small>${scene.memory.memoryScope === 'current'
      ? '기억은 기간과 관계없이 현재 공유 중인 내용입니다.'
      : `기억은 최근 ${PERIOD_WORDS[timeWindow.value]} 중 지금 읽을 수 있는 보존 기록입니다.`} 광장에는 최근 글 중 공개·내부 글만 표시합니다.</small>
  </section>`
}

type Reading = Pick<View, 'scene' | 'select'> & { row: RecordView }

function Replacements({ scene, row, select }: Reading) {
  const claim = row.memory
  if (!claim?.retracted) return null
  // Only a replacement explicitly identified by this reader's log can carry
  // the visitor across claim ids. Never join on text, author, or proximity.
  const links = scene.memory.records.filter(item => item.replaces === claim.factId)
  if (!links.length) return html`<small>이 기간의 기록에서는 후속 기억을 확인할 수 없습니다.</small>`
  return links.map(link => html`<button type="button" className="btn-ghost btn-sm" key=${link.key}
    onClick=${() => select(choose(link))}>후속 기억 · ${link.title}</button>`)
}

function Selected({ scene, row, select }: Reading) {
  const [, ...links] = trail(scene, row)
  const group = participants(scene, row)
  const peers = relatedMemory(scene, row)
  return html`<article className="wl-selected">
    <small>${row.line} ${timestamp(row)}</small>
    ${row.before && html`<p>${row.before}</p><span aria-hidden="true">↓</span>`}
    ${row.opposing && html`<p>${row.opposing}</p><small>↔ 서로 충돌하는 주장</small>`}
    <h3>${row.title}</h3>
    ${row.detail && html`<p>${row.detail}</p>`}
    ${row.place === 'memory' && peers.length > 0 && html`<div className="wl-actions">
      <small>직접 연결된 기억</small>
      ${peers.map(peer => {
        const relations = row.peers?.filter(link => link.key === peer.key).map(link => {
          const relation = labelForWorldEdgeKind(link.kind)
          if (link.kind === 'contradicts') return relation
          return link.fromHere ? `선택한 기억이 ${relation}한 문장` : `선택한 기억을 ${relation}한 문장`
        }) ?? []
        return html`<button type="button" className="btn-ghost btn-sm" key=${peer.key}
          onClick=${() => select(choose(peer))}>${[...relations, peer.title].join(' · ')}</button>`
      })}
    </div>`}
    <div className="wl-actions">
      <a href=${row.href}>${PLACES[row.place]}에서 열기 →</a>
      <${Replacements} scene=${scene} row=${row} select=${select} />
      ${links.map(link => html`<button type="button" key=${link.key} className="btn-ghost btn-sm"
        onClick=${() => select(choose(link))}>${PLACES[link.place]} · ${link.title}</button>`)}
    </div>
    ${group.length > 0 && html`<div className="wl-actions">
      <small>${row.place === 'task' ? '이 Task로 턴을 시작한 Keeper' : '이 Goal에 연결된 Task'}</small>
      ${group.map(link => html`<button type="button" className="btn-ghost btn-sm" key=${link.key}
        onClick=${() => select(choose(link))}>${link.title} · ${link.line}</button>`)}
    </div>`}
  </article>`
}

// Filtering only changes this list. It never changes the records an open
// question is about, and the search text never travels to the guide.
function RecordQueue({ rows, focus, select, memory, history }: Pick<View, 'select'> & {
  rows: readonly RecordView[]; focus: RecordView | null; memory: boolean; history: boolean
}) {
  const [count, setCount] = useState(PAGE)
  const [filter, setFilter] = useState('')
  const searchRef = useRef<HTMLInputElement>(null)
  const term = filter.trim().normalize()
  const found = useMemo(() => {
    if (!term) return rows
    if (history && /^r\d+$/i.test(term)) return rows.filter(row => row.key === 'memory:' + term.slice(1))
    return rows.filter(row => matchesSearchQuery(term,
      [row.line, row.title, row.before, row.opposing, row.detail].map(text => text?.normalize())))
  }, [rows, term, history])
  // A short result or an incoming read must not unmount a focused search.
  if (!memory && rows.length === 0) return null
  return html`<div>
    ${memory && html`<div className="wl-flex">
      <input ref=${searchRef} type="search" enterKeyHint="search" aria-label=${history ? '변경 목록 검색' : '현재 기억 검색'}
        data-shortcut-search="true" placeholder=${history ? '내용, Keeper, 기록 번호로 찾기' : '내용이나 Keeper로 찾기'} value=${filter}
        onChange=${(event: ChangeEvent<HTMLInputElement>) => {
          setFilter(event.currentTarget.value)
          setCount(PAGE)
        }}
        onKeyDown=${(event: KeyboardEvent<HTMLInputElement>) => {
          if (isDismissEscape(event) && filter !== '') {
            event.preventDefault()
            event.stopPropagation()
            setFilter('')
            setCount(PAGE)
          }
        }} />
      ${rows.length > 0 && html`<small role="status">${term ? `검색 결과 ${found.length}건` : `전체 ${rows.length}건`}</small>`}
    </div>`}
    ${term && found.length === 0 && html`<div className="wl-flex">
      <p>검색 조건에 맞는 기록이 없습니다.</p>
      <button type="button" className="btn-ghost btn-sm" onClick=${() => {
        setFilter('')
        setCount(PAGE)
        searchRef.current?.focus()
      }}>검색어 지우기</button>
    </div>`}
    ${(rows.length > 1 || !focus || term) && found.length > 0 && html`<ol className="wl-queue" aria-label="기록 목록">
      ${found.slice(0, count).map(row => html`<li key=${row.key}>
        <button type="button" aria-pressed=${focus === row} onClick=${() => select(choose(row))}>
          <span>${row.title}</span> <small>${row.line} ${timestamp(row)}</small>
        </button>
      </li>`)}
    </ol>`}
    ${count < found.length && html`<button type="button" className="btn-ghost btn-sm"
      onClick=${() => setCount(count + PAGE)}>기록 더 보기</button>`}
  </div>`
}

export function Inspector(props: View) {
  const { scene, picture, pick, select } = props
  if (!pick) return html`<${Digest} ...${props} />`
  const { place } = pick
  const district = scene[place]
  const rows = district.records
  const focus = findFocus(scene, pick)
  const index = focus ? rows.indexOf(focus) : -1
  const older = index < 0 ? undefined : rows[index + 1]
  const newer = index < 1 ? undefined : rows[index - 1]
  const memory = place === 'memory'
  const history = memory && district.memoryScope !== 'current'
  const later = history && pick.key && focus ? laterChange(scene, focus, pick.compareTo) : null
  return html`<section aria-label="장소 기록">
    <div className="wl-flex">
      <h2>${namesFor(picture)[place]} · ${memory && !history ? '현재 공유 기억' : PLACES[place]}</h2>
      <div className="wl-actions">
        ${memory && html`<button type="button" className="btn-ghost btn-sm" aria-pressed=${Boolean(pick.collection)}
          onClick=${() => select(pick.collection ? { place: 'memory', key: null } : { place: 'memory', key: null, collection: true })}>
          기억 전체 선택</button>`}
        <button type="button" className="btn-ghost btn-sm" onClick=${() => select(null)}>전체 장면</button>
      </div>
    </div>
    ${history && html`<div className="wl-flex">
      <${PeriodSwitch} choices=${TIME_WINDOWS} of="바뀐 기억" />
      ${!pick.collection && html`<div className="wl-actions">
        <button type="button" className="btn-ghost btn-sm" disabled=${!older}
          onClick=${() => older && select(choose(older))}>← 이전 기록</button>
        <button type="button" className="btn-ghost btn-sm" disabled=${!newer}
          onClick=${() => newer && select(choose(newer))}>다음 기록 →</button>
      </div>`}
    </div>`}
    ${district.memoryPeriod && html`<p><small>현재 권한으로 읽을 수 있는 보존 기록만 집계합니다.<br />
      ${observedChanges(district.memoryPeriod)}</small></p>`}
    ${district.note && html`<small>${district.note}</small>`}
    ${pick.key && html`<div className="wl-flex">
      <small>${!history ? '기록을 선택했습니다.' : pick.compareTo ? '두 변경을 함께 선택했습니다.' : '선택한 변경만 해설합니다.'}</small>
      ${pick.compareTo ? html`<button type="button" className="btn-ghost btn-sm"
        onClick=${() => select({ place, key: pick.key })}>변경 하나만 보기</button>`
        : later && html`<button type="button" className="btn-ghost btn-sm"
          onClick=${() => select({ place, key: pick.key, compareTo: later.key })}>이후 변화 비교</button>`}
      <button type="button" className="btn-ghost btn-sm" onClick=${() => select({ place, key: null })}>
        ${history ? '최신 기록 따라가기' : '선택 해제'}
      </button>
    </div>`}
    ${pick.collection && rows.length ? html`<p role="status">이 범위의 기억 ${rows.length}건을 모두 선택했습니다.
      검색은 아래 목록만 좁힙니다. 기억 하나를 누르면 그 기록을 선택합니다.</p>`
      : focus ? html`<${Selected} scene=${scene} row=${focus} select=${select} />`
      : html`<p role="status">${district.state !== 'ready' ? report(district, place)
        : pick.key ? '선택한 기록은 지금 이 목록에서 확인할 수 없습니다.' : '현재 표시할 기록이 없습니다.'}</p>`}
    ${pick.compareTo && focus && (later ? html`<div className="wl-selected">
      <small>같은 기억의 후속 변경 · ${later.line} ${timestamp(later)}</small>
      <h3>${later.title}</h3>
      <div className="wl-actions">
        <a href=${later.href}>후속 변경 원문 →</a>
        <${Replacements} scene=${scene} row=${later} select=${select} />
      </div>
    </div>` : html`<p role="status">비교하던 후속 변경을 이 기간에 확인할 수 없습니다.</p>`)}
    <${RecordQueue} key=${district.memoryScope} rows=${rows} focus=${focus} select=${select} memory=${memory} history=${history} />
  </section>`
}
