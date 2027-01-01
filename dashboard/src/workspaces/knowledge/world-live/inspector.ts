import { useCallback, useLayoutEffect, useRef, useState, type ChangeEvent, type KeyboardEvent, type ReactNode, type RefObject } from 'react'
import { PERIOD_WORDS, PeriodSwitch } from '../../../components/common/period-switch'
import { TIME_WINDOWS, timeWindow } from '../../../core/time-window'
import { TASK_STATUS_COPY } from '../../../lib/copy'
import { formatTimestampKo } from '../../../lib/format-time'
import { html } from '../../../lib/html'
import { isDismissEscape } from '../../../lib/keyboard'
import { ROUTE } from '../../../routes/paths'
import { READING_PAGE, useReadingResults, type ReadingResults } from './reading-results'
import { ReviewChoice, ReviewControls, ReviewLabel } from './review-controls'
import { labelForWorldEdgeKind } from '../memory-graph-model'
import { goalPhaseLabel } from '../../work/types'
import { choose, namesFor, openPlace, report, type View } from './map'
import { evidence, findFocus, laterChange, recordCaption, sameSelection, WHOLE_MEMORY, type Selection } from './narration'
import { relatedMemory } from './current-memory'
import { ProposalSources } from './world-proposal'
import { observedChanges, participants, PLACES, PLACES_IN_ORDER, trail, type District, type MemoryPeer, type RecordView } from './scene'

export function timestamp(row: RecordView) {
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

function ReadingNotes({ place, district }: { place: RecordView['place']; district: District }) {
  return html`
    ${place === 'board' && district.outsideView && html`<div className="wl-actions">
      <small>최근 공개·내부 글만 표시합니다.</small>
      <a className="wl-board-more" href=${`#${ROUTE.knowledgeBoard}`}>Board에서 이전 글 보기</a>
    </div>`}
    ${district.note && html`<small>${district.note}</small>`}
  `
}

function Digest({ scene, select }: View) {
  return html`<section aria-label="현재 장면">
    <div className="wl-flex"><h2>지금 이곳에서</h2><small>장소를 누르면 기록을 따라갑니다</small></div>
    <ul className="wl-digest">${PLACES_IN_ORDER.map(place => {
      const district = scene[place]
      const row = district.records[0]
      const work = row && place === 'turn' ? trail(scene, row).slice(1) : []
      return html`<li key=${place}>
        <button type="button" aria-disabled=${!!district.reportRead}
          onClick=${() => { if (!district.reportRead) select(openPlace(scene, place)) }}>
          <small>${PLACES[place]}</small>
          <span>${row && (place === 'task' || place === 'goal') ? html`<${WorkStates} records=${district.records} />`
            : row ? html`<b>${row.title}</b> · ${row.line}
            ${work.length > 0 && ` · ${work.map(item => item.title).join(' → ')}`}` : report(district, place)}</span>
          ${district.reportRead ? html`<small>갱신 중</small>` : row && place !== 'task' && timestamp(row)}
        </button>
        <${ReadingNotes} place=${place} district=${district} />
      </li>`
    })}</ul>
    <small>${scene.memory.memoryScope === 'current'
      ? '기억은 기간과 관계없이 현재 공유 중인 내용입니다.'
      : `기억은 최근 ${PERIOD_WORDS[timeWindow.value]} 중 지금 읽을 수 있는 보존 기록입니다.`} 광장에는 최근 글 중 공개·내부 글만 표시합니다.</small>
  </section>`
}

type Reading = Pick<View, 'scene' | 'select'> & { row: RecordView }

export function Replacements({ scene, row, select }: Reading) {
  const claim = row.memory
  if (!claim?.retracted) return null
  // Only a replacement explicitly identified by this reader's log can carry
  // the visitor across claim ids. Never join on text, author, or proximity.
  const links = scene.memory.records.filter(item => item.replaces === claim.factId)
  if (!links.length) return html`<small>이 기간의 기록에서는 후속 기억을 확인할 수 없습니다.</small>`
  return links.map(link => html`<button type="button" className="btn-ghost btn-sm" key=${link.key}
    onClick=${() => select(choose(link))}>후속 기억 · ${link.title}</button>`)
}

function relativeLabel(link: MemoryPeer) {
  const relation = labelForWorldEdgeKind(link.kind)
  if (link.kind === 'contradicts') return relation
  return link.fromHere ? `선택한 기억이 ${relation}한 문장` : `선택한 기억을 ${relation}한 문장`
}

export function Selected({ scene, row, select, reader = false, exact = false }: Reading & { reader?: boolean; exact?: boolean }) {
  const [, ...links] = trail(scene, row)
  const group = participants(scene, row)
  const peers = relatedMemory(scene, [row])
  return html`<article className="wl-selected">
    <small>${recordCaption(row)} ${timestamp(row)}</small>
    ${row.before && html`<p>${reader && html`<small>이전 문장</small>`}${row.before}</p><span aria-hidden="true">↓</span>`}
    ${row.opposing && html`<p>${row.opposing}</p><small>↔ 서로 충돌하는 주장</small>`}
    <h3>${row.title}</h3>
    ${row.place === 'memory' && html`<${ReviewControls} row=${row} />`}
    ${reader && row.state === 'current' && row.detail
      ? html`<details><summary>기억 분류</summary><p>${row.detail}</p></details>`
      : row.detail && html`<p>${row.detail}</p>`}
    ${row.place === 'memory' && peers.length > 0 && html`<div className="wl-actions">
      <small>직접 연결된 기억</small>
      ${peers.map(peer => {
        const connections = row.peers?.filter(link => link.key === peer.key) ?? []
        const labels = connections.map(relativeLabel)
        if (reader) return html`<div className="wr-peer" key=${peer.key}
          data-conflict=${connections.some(link => link.kind === 'contradicts')}>
          <small>${labels.join(' · ')} · ${peer.line}</small>
          <button type="button" onClick=${() => select(choose(peer))}>${peer.title}</button>
          ${connections.map(link => link.reason && html`<p key=${link.seq}>${link.reason}</p>`)}
        </div>`
        return html`<button type="button" className="btn-ghost btn-sm" key=${peer.key}
          onClick=${() => select(choose(peer))}>${[...labels, peer.title].join(' · ')}</button>`
      })}
    </div>`}
    <div className="wl-actions">
      ${reader && row.changeHref && html`<a href=${row.changeHref}>이 판의 변경 보기 →</a>`}
      ${!exact && html`<a href=${scene[row.place].reportRead ? undefined : row.href}
         aria-disabled=${!!scene[row.place].reportRead}>${reader
           ? row.state === 'current' ? '관계 지도에서 열기' : '이 변경만 열기'
           : `${PLACES[row.place]}에서 열기`} →</a>`}
      ${exact && row.versionHref && html`<a href=${row.versionHref}>기록된 판 분석 →</a>`}
      ${exact && row.graphHref && html`<a href=${row.graphHref}>현재 기억을 지도에서 열기 →</a>`}
      ${!exact && html`<${Replacements} scene=${scene} row=${row} select=${select} />`}
      ${links.map(link => html`<button type="button" key=${link.key} className="btn-ghost btn-sm"
        disabled=${!!scene[link.place].reportRead} onClick=${() => select(choose(link))}>${PLACES[link.place]} · ${link.title}</button>`)}
    </div>
    ${group.length > 0 && html`<div className="wl-actions">
      <small>${row.place === 'task' ? '이 Task로 턴을 시작한 Keeper' : '이 Goal에 연결된 Task'}</small>
      ${group.map(link => html`<button type="button" className="btn-ghost btn-sm" key=${link.key}
        disabled=${!!scene[link.place].reportRead} onClick=${() => select(choose(link))}>${link.title} · ${link.line}</button>`)}
    </div>`}
  </article>`
}

// A private record must leave the DOM during revalidation. Keep only the
// reading position, keyed by the selected record or the search term.
export function useReadingPosition(identity: string | null, available: boolean, page?: {
  readonly rows: readonly RecordView[]
  readonly count: number
  readonly show: (count: number) => void
}) {
  const { rows, count, show } = page ?? {}
  const ref = useRef<HTMLDivElement>(null)
  const position = useRef<{
    identity: string | null; top: number
    anchor?: { key: string; offset: number; remaining: number }
  } | null>(null)
  function onScroll() {
    const box = ref.current
    if (!available || !box) return
    const top = box.scrollTop
    const list = top > 0 && box.querySelector('ol')
    if (list && rows) {
      const start = box.getBoundingClientRect().top
      const index = Array.from(list.children).findIndex(child => child.getBoundingClientRect().bottom > start)
      const element = list.children[index]
      const row = rows[index]
      if (element && row) {
        position.current = { identity, top, anchor: {
          key: row.key, offset: element.getBoundingClientRect().top - start, remaining: list.children.length - index,
        } }
        return
      }
    }
    position.current = { identity, top }
  }
  useLayoutEffect(() => {
    const box = ref.current
    const last = position.current
    if (!box || !available || !last) return
    if (identity !== last.identity) {
      position.current = null
      box.scrollTop = 0
      return
    }
    const { anchor } = last
    if (anchor && rows && show && count !== undefined) {
      const index = rows.findIndex(row => row.key === anchor.key)
      // After a burst, even the first visible record can have left the
      // rendered page. Restore its tail before measuring the scroll offset.
      const through = Math.min(rows.length, index + anchor.remaining)
      if (index >= 0 && through > count) {
        show(through)
        return
      }
      const element = box.querySelector('ol')?.children[index]
      if (element) {
        box.scrollTop += element.getBoundingClientRect().top - box.getBoundingClientRect().top - anchor.offset
        return
      }
    }
    box.scrollTop = last.top
  }, [identity, available, rows, count, show])
  return { ref, onScroll }
}

type Search = { searchRef: RefObject<HTMLInputElement | null> }

// Filtering only changes this list. It never changes the records an open
// question is about, and the search text never travels to the guide.
export function RecordQueue({ district, focus, memory, history, searchRef, results, empty, recovery, onAskAll }: Search & {
  empty?: string
  recovery?: ReactNode
  onAskAll?: () => void
  district: District; focus: RecordView | null; memory: boolean; history: boolean; results: ReadingResults
}) {
  const { records: rows, state } = district
  const { found, filter, term, count, setCount, filterBy, pick } = results
  const narrowed = results.reviewFilter !== 'ALL'
  const scroll = useReadingPosition(JSON.stringify([term, results.reviewFilter]), state === 'ready' || !!district.reportRead, { rows: found, count, show: setCount })
  const busy = state === 'stale' || state === 'loading'
  // Rechecking permissions removes the entire list, including a focused
  // button. Keep just its key. Moving elsewhere cancels the return trip.
  const focused = useRef<string | null>(null)
  const resume = useRef<string | null>(null)
  const { list } = results
  const box = scroll.ref
  const bindList = useCallback((node: HTMLOListElement | null) => {
    if (!node && memory && list.current?.contains(document.activeElement)) {
      resume.current = focused.current
      box.current?.focus({ preventScroll: true })
    }
    list.current = node
  }, [box, list, memory])
  useLayoutEffect(() => {
    const key = resume.current
    if (!key || busy) return
    resume.current = null
    if (document.activeElement === box.current) results.focusRow({ key, reveal: false })
  })
  if (!memory && (rows.length === 0 || (rows.length === 1 && focus))) return null
  return html`<div className="wl-index">
    ${memory && html`<div className="wl-flex wl-filter">
      <input ref=${searchRef} type="search" enterKeyHint="search" aria-label=${history ? '변경 목록 검색' : '현재 기억 검색'}
        aria-description="붙어 있는 영문과 숫자는 모두 입력하세요."
        data-shortcut-search="true" placeholder=${history ? '내용, Keeper, 기록 번호' : '내용이나 Keeper로 찾기'} value=${filter}
        onChange=${(event: ChangeEvent<HTMLInputElement>) => filterBy(event.currentTarget.value)}
        onKeyDown=${(event: KeyboardEvent<HTMLInputElement>) => {
          if (event.nativeEvent.isComposing) return
          if (event.key === 'ArrowDown' && found.length) {
            event.preventDefault()
            results.list.current?.querySelector('button')?.focus()
          } else if (isDismissEscape(event) && filter !== '') {
            event.preventDefault()
            event.stopPropagation()
            filterBy('')
          }
        }} />
      <${ReviewChoice} results=${results} />
      <div className="wl-result-count" role="status">
        ${results.additions > 0
          ? html`<button type="button" className="btn-ghost btn-sm" onClick=${() => {
            if (scroll.ref.current) scroll.ref.current.scrollTop = 0
            scroll.onScroll()
            results.reveal()
          }}>
            ${term || narrowed ? '새 결과' : history ? '새 변경' : '새 기억'} ${results.additions}건 보기</button>`
          : html`<small>${state !== 'ready' ? report(district, 'memory')
            : narrowed && !results.reviews?.available ? '내 표시 확인 불가'
              : term ? `검색 결과 ${found.length}건` : narrowed ? `결과 ${found.length}건` : `전체 ${rows.length}건`}</small>`}
      </div>
    </div>`}
    <div className="wl-results" ...${scroll} aria-busy=${busy} tabIndex=${memory ? -1 : undefined}
      role=${memory ? 'group' : undefined} aria-label=${memory ? '기록 검색 결과' : undefined}>
      ${memory && state !== 'ready' && html`<p className="wl-empty">${busy
        ? '공유 기억과 원장을 대조하고 있습니다.' : '기억을 읽지 못했습니다. 다시 읽기를 눌러 주세요.'}</p>`}
      ${state === 'unavailable' && recovery}
      ${memory && state === 'ready' && !found.length && (results.additions
        ? html`<p className="wl-empty">위 버튼을 눌러 새로 도착한 기록을 확인하세요.</p>`
        : narrowed ? html`<div className="wl-empty">
          <p>${!results.reviews?.available ? '내 표시를 읽지 못했습니다. 다시 읽어 주세요.'
            : results.unknownMarks ? '표시를 확인할 수 없는 기록은 전체에서 볼 수 있습니다.' : '이 조건에 맞는 표시가 없습니다.'}</p>
          <button type="button" className="btn-ghost btn-sm" onClick=${() => {
            results.filterReviews('ALL')
            searchRef.current?.focus()
          }}>내 표시 전체 보기</button>
        </div>` : term ? html`<div className="wl-empty">
        <p>이 목록에서 일치하는 문구를 찾지 못했습니다.</p>
        ${results.boundaries && html`<p>붙어 있는 영문과 숫자는 모두 입력하세요.</p>`}
        ${onAskAll && html`<p>다른 표현으로 적힌 내용은 AI에 질문해 보세요. 검색어는 보내지 않습니다.</p>`}
        <div className="wl-actions">
          ${onAskAll && html`<button type="button" className="btn-ghost btn-sm" onClick=${onAskAll}>
            ${history ? '이 기간의 변경' : '현재 기억'} 전체에 질문 쓰기 · ${rows.length}건
          </button>`}
          <button type="button" className="btn-ghost btn-sm" onClick=${() => {
            filterBy('')
            searchRef.current?.focus()
          }}>검색어 지우기</button>
        </div>
      </div>` : html`<p className="wl-empty">${empty ?? (history ? '이 기간에 확인할 수 있는 변경이 없습니다.' : '현재 표시할 기억이 없습니다.')}</p>`)}
      ${found.length > 0 && html`<ol ref=${bindList} className="wl-queue" aria-label="기록 목록">
        ${found.slice(0, count).map(row => html`<li key=${row.key}>
          <button type="button" aria-pressed=${focus === row} aria-disabled=${!!district.reportRead}
            onFocus=${() => { focused.current = row.key }}
            onClick=${() => { if (!district.reportRead) pick(row) }}>
            <span>${row.title}</span>
            <small>
              ${row.place === 'memory' && row.peers?.some(link => link.kind === 'contradicts')
                && html`<b className="wl-contradiction">충돌</b>`}
              <span>${row.line} ${timestamp(row)}</span>
              ${memory && html`<${ReviewLabel} row=${row} results=${results} />`}
            </small>
          </button>
        </li>`)}
      </ol>`}
      ${count < found.length && html`<button type="button" className="btn-ghost btn-sm"
        onClick=${results.more}>기록 더 보기</button>`}
      ${found.length > 0 && results.unknownMarks > 0 && html`<small>
        표시를 대조할 수 없는 ${results.unknownMarks}건은 전체에서 볼 수 있습니다.</small>`}
    </div>
  </div>`
}

type Choice = Pick<View, 'scene' | 'select'> & { pick: Selection; results: ReadingResults }

/** Never rebuild a question from the filter text. The queue already knows
 * which records the reader found, including results past the first page. */
export function CollectionOptions({ scene, pick, results, select, canAsk, disabled }: Choice & {
  canAsk: boolean; disabled?: boolean
}) {
  const whole = sameSelection(pick, WHOLE_MEMORY)
  const filtered = canAsk && (!!results.term || results.reviewFilter !== 'ALL')
  const selection: Selection | null = filtered
    ? { ...WHOLE_MEMORY, matches: results.found.map(row => row.key) }
    : null
  const selected = sameSelection(pick, selection)
  const first = openPlace(scene, 'memory')
  return html`<div className="wl-actions">
    ${selection && html`<button type="button" className="btn-ghost btn-sm"
      aria-pressed=${selected} disabled=${disabled || !results.found.length}
      onClick=${() => select(selected ? first : selection)}>
      검색 결과 ${results.found.length}건 선택</button>`}
    <button type="button" className="btn-ghost btn-sm" aria-pressed=${whole}
      disabled=${disabled || !scene.memory.records.length}
      onClick=${() => select(whole ? first : WHOLE_MEMORY)}>
      기억 전체 선택</button>
  </div>`
}

export function CollectionSummary({ scene, pick, select }: Omit<Choice, 'results'>) {
  const [limit, show] = useState(READING_PAGE)
  if (!pick.collection) return null
  if (!pick.matches) return html`<p role="status">이 범위의 기억 ${scene.memory.records.length}건을 모두 선택했습니다.
    검색은 목록만 좁힙니다. 기억 하나를 누르면 그 기록을 선택합니다.</p>`
  const selected = evidence(scene, pick)
  if (!selected.length) return html`<p role="status">선택한 검색 결과를 모두 확인할 수 없습니다. 다시 선택하세요.</p>`
  const matched = new Set(pick.matches)
  const linked = selected.length - matched.size
  return html`<div className="wl-chosen">
    <p role="status"><strong>검색 결과 ${matched.size}건${linked > 0 && ` · 직접 연결된 기억 ${linked}건`}</strong>
      <small>검색 조건을 바꿔도 선택은 유지됩니다. 원문을 눌러 확인하세요.</small></p>
    <ol className="wl-queue" aria-label="질문에 선택한 기억">
      ${selected.slice(0, limit).map(row => {
        const primary = matched.has(row.key)
        const links = row.place === 'memory' ? row.peers?.filter(edge => matched.has(edge.key)) : undefined
        const roles = new Set(links?.map(edge => edge.kind))
        return html`<li key=${row.key}>
          <button type="button" onClick=${() => select(choose(row))}>
            <small><b>${primary ? '검색 결과' : '직접 연결'}</b>
              ${[...roles].map(kind => html`<b key=${kind} className=${kind === 'contradicts' ? 'wl-contradiction' : undefined}>
                ${labelForWorldEdgeKind(kind)}</b>`)}
              <span>${row.line} ${timestamp(row)}</span>
            </small>
            <span>${row.title}</span>
          </button>
        </li>`
      })}
    </ol>
    ${selected.length > limit && html`<button type="button" className="btn-ghost btn-sm"
      onClick=${() => show(limit + READING_PAGE)}>선택한 기억 더 보기</button>`}
  </div>`
}

function Records({ scene, picture, pick, select, searchRef, showConflicts, canAsk }: Omit<View, 'pick'> & Search & {
  pick: NonNullable<View['pick']>; showConflicts: () => void; canAsk: boolean
}) {
  const { place } = pick
  const district = scene[place]
  const rows = district.records
  const focus = findFocus(scene, pick)
  const memory = place === 'memory'
  const history = memory && district.memoryScope !== 'current'
  const results = useReadingResults({ district, focus, history, pinned: memory && !!pick.key, select, searchRef })
  const { found, index, older, newer, source } = results
  const later = history && pick.key && focus ? laterChange(scene, focus, pick.compareTo) : null
  const scroll = useReadingPosition(pick.key ?? focus?.key ?? null, district.state === 'ready' || !!district.reportRead)
  const queue = html`<${RecordQueue} key=${district.memoryScope} district=${district} focus=${focus}
    results=${results} memory=${memory} history=${history} searchRef=${searchRef} />`
  return html`<section className=${memory ? 'wl-archive' : undefined} aria-label="장소 기록">
    <div className="wl-flex">
      <div className="wl-actions">
        <h2>${namesFor(picture)[place]} · ${memory && !history ? '현재 공유 기억' : PLACES[place]}</h2>
        ${(place === 'turn' || place === 'goal' || place === 'task') && html`<small className="wl-observation"
          aria-hidden=${!district.reportRead}>마지막 조회 · 갱신 중</small>`}
        ${history && html`<${PeriodSwitch} choices=${TIME_WINDOWS} of="바뀐 기억" />`}
      </div>
      <div className="wl-actions">
        ${memory && html`<button type="button" className="btn-ghost btn-sm" onClick=${showConflicts}>충돌 원문 대조 ↓</button>`}
        <button type="button" className="btn-ghost btn-sm" onClick=${() => select(null)}>전체 장면</button>
      </div>
    </div>
    ${memory && html`<p className="wl-hint">${history
      ? '목록에서 변경을 고르면 그때의 문장과 원문을 볼 수 있습니다. 새 기록이 와도 선택은 유지됩니다.'
      : '기간과 관계없이 지금 공유된 기억입니다. 기억을 고르면 제안한 Keeper와 연결된 문장을 볼 수 있습니다.'}</p>`}
    <div className="wl-browser">
      ${memory && queue}
      <div className="wl-detail">
        ${memory && html`<div className="wl-flex wl-options">
          ${history && !pick.collection && html`<div className="wl-actions">
            <button type="button" className="btn-ghost btn-sm" disabled=${!older}
              onClick=${() => older && results.pick(older)}>← 이전 기록</button>
            <button type="button" className="btn-ghost btn-sm" disabled=${!newer}
              onClick=${() => newer && results.pick(newer)}>다음 기록 →</button>
          </div>`}
          <${CollectionOptions} scene=${scene} select=${select} pick=${pick} results=${results}
            canAsk=${canAsk} disabled=${district.state !== 'ready' || district.onlyAdditions} />
        </div>`}
        <div className="wl-paper" ...${scroll}>
          ${memory && focus && index < 0 && !results.outsideReview && (results.term || source) && html`<div className="wl-outside wl-flex">
            <small>${results.term ? '검색 결과 밖의 선택' : '목록 밖의 연결된 기억'}${source?.publicRef && focus.publicRef
              ? ` · ${source.publicRef} → ${focus.publicRef}` : ''}</small>
            <button type="button" className="btn-ghost btn-sm" onClick=${results.back}>
              ${source?.publicRef ? `${source.publicRef} ` : ''}${results.term ? '검색 결과로 돌아가기' : '목록으로 돌아가기'}</button>
          </div>`}
          ${pick.key && html`<div className="wl-flex">
            <small>${!history ? '선택한 기록' : pick.compareTo ? '두 변경 비교' : '기록 고정'}
              ${memory && index >= 0 && ` · ${index + 1} / ${found.length}`}</small>
            ${pick.compareTo ? html`<button type="button" className="btn-ghost btn-sm"
              onClick=${() => select({ place, key: pick.key })}>변경 하나만 보기</button>`
              : history && html`<button type="button" className="btn-ghost btn-sm" disabled=${!later}
                onClick=${() => later && select({ place, key: pick.key, compareTo: later.key })}>이후 변화 비교</button>`}
            <button type="button" className="btn-ghost btn-sm" onClick=${() => {
              if (history) results.filterBy('')
              results.filterReviews('ALL')
              select({ place, key: null, follow: true })
            }}>
              ${history ? '최신 기록 따라가기' : '선택 해제'}
            </button>
          </div>`}
          ${history && !pick.collection && !pick.key && html`<div className="wl-flex">
            <small>최신 기록을 따라가는 중</small>
            <button type="button" className="btn-ghost btn-sm" disabled=${!focus}
              onClick=${() => focus && select(choose(focus))}>이 기록 고정</button>
          </div>`}
          ${pick.collection && rows.length ? html`<${CollectionSummary} scene=${scene} pick=${pick} select=${select} />`
            : focus ? html`<${Selected} scene=${scene} row=${focus} select=${results.related} />`
            : html`<p className="wl-empty" role="status">${district.state !== 'ready' ? report(district, place)
              : pick.key ? '선택한 기록은 지금 이 목록에서 확인할 수 없습니다.' : '현재 표시할 기록이 없습니다.'}</p>`}
          ${memory && !history && !pick.collection && (focus || district.state !== 'ready')
            && html`<${ProposalSources} row=${focus} />`}
          ${pick.compareTo && focus && (later ? html`<div className="wl-selected">
            <small>같은 기억의 후속 변경 · ${later.line} ${timestamp(later)}</small>
            <h3>${later.title}</h3>
            <div className="wl-actions">
              <a href=${later.href}>후속 변경 원문 →</a>
              <${Replacements} scene=${scene} row=${later} select=${results.related} />
            </div>
          </div>` : html`<p role="status">비교하던 후속 변경을 이 기간에 확인할 수 없습니다.</p>`)}
          ${district.memoryPeriod && html`<p><small>현재 권한으로 읽을 수 있는 보존 기록만 집계합니다.<br />
            ${observedChanges(district.memoryPeriod)}</small></p>`}
          <${ReadingNotes} place=${place} district=${district} />
        </div>
      </div>
      ${!memory && queue}
    </div>
  </section>`
}

export function Inspector(props: View & Search & { showConflicts: () => void; canAsk: boolean }) {
  const { pick, scene } = props
  const scope = pick?.place === 'memory' ? scene.memory.memoryScope ?? 'changes' : pick?.place
  return pick ? html`<${Records} key=${scope} ...${props} />` : html`<${Digest} ...${props} />`
}
