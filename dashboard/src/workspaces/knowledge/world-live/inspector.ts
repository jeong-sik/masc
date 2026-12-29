import { useState } from 'react'
import { PERIOD_WORDS, PeriodSwitch } from '../../../components/common/period-switch'
import { TIME_WINDOWS, timeWindow } from '../../../core/time-window'
import { formatTimestampKo } from '../../../lib/format-time'
import { html } from '../../../lib/html'
import { choose, namesFor, report, type View } from './map'
import { findFocus, laterChange } from './narration'
import { participants, PLACES, PLACES_IN_ORDER, trail, type RecordView } from './scene'

const PAGE = 8

function timestamp(row: RecordView) {
  return row.at === null ? null : html`<time>${formatTimestampKo(row.at / 1000)}</time>`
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
          <span>${row ? html`<b>${row.title}</b> · ${row.line}
            ${work.length > 0 && ` · ${work.map(item => item.title).join(' → ')}`}` : report(district, place)}</span>
          ${row && timestamp(row)}
        </button>
        ${district.note && html`<small>${district.note}</small>`}
      </li>`
    })}</ul>
    <small>기억은 최근 ${PERIOD_WORDS[timeWindow.value]}의 변경입니다. 광장에는 최근 글 중 공개·내부 글만 표시합니다.</small>
  </section>`
}

function Selected({ scene, row, select }: Pick<View, 'scene' | 'select'> & { row: RecordView }) {
  const [, ...links] = trail(scene, row)
  const group = participants(scene, row)
  return html`<article className="wl-selected">
    <small>${row.line} ${timestamp(row)}</small>
    ${row.before && html`<p>${row.before}</p><span aria-hidden="true">↓</span>`}
    ${row.opposing && html`<p>${row.opposing}</p><small>↔ 서로 충돌하는 주장</small>`}
    <h3>${row.title}</h3>
    ${row.detail && html`<p>${row.detail}</p>`}
    <div className="wl-actions">
      <a href=${row.href}>${PLACES[row.place]}에서 열기 →</a>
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

export function Inspector(props: View) {
  const { scene, picture, pick, select } = props
  const [count, setCount] = useState(PAGE)
  if (!pick) return html`<${Digest} ...${props} />`
  const { place } = pick
  const district = scene[place]
  const rows = district.records
  const focus = findFocus(scene, pick)
  const index = focus ? rows.indexOf(focus) : -1
  const older = index < 0 ? undefined : rows[index + 1]
  const newer = index < 1 ? undefined : rows[index - 1]
  const history = place === 'memory'
  const later = history && pick.key && focus ? laterChange(scene, focus, pick.compareTo) : null
  return html`<section aria-label="장소 기록">
    <div className="wl-flex">
      <h2>${namesFor(picture)[place]} · ${PLACES[place]}</h2>
      <button type="button" className="btn-ghost btn-sm" onClick=${() => select(null)}>전체 장면</button>
    </div>
    ${history && html`<div className="wl-flex">
      <${PeriodSwitch} choices=${TIME_WINDOWS} of="바뀐 기억" />
      <div className="wl-actions">
        <button type="button" className="btn-ghost btn-sm" disabled=${!older}
          onClick=${() => older && select(choose(older))}>← 이전 기록</button>
        <button type="button" className="btn-ghost btn-sm" disabled=${!newer}
          onClick=${() => newer && select(choose(newer))}>다음 기록 →</button>
      </div>
    </div>`}
    ${district.note && html`<small>${district.note}</small>`}
    ${pick.key && html`<div className="wl-flex">
      <small>${!history ? '기록을 선택했습니다.' : pick.compareTo ? '두 변경을 함께 선택했습니다.' : '선택한 변경만 해설합니다.'}</small>
      ${pick.compareTo ? html`<button type="button" className="btn-ghost btn-sm"
        onClick=${() => select({ place, key: pick.key })}>변경 하나만 보기</button>`
        : later && html`<button type="button" className="btn-ghost btn-sm"
          onClick=${() => select({ ...pick, compareTo: later.key })}>이후 변화 비교</button>`}
      <button type="button" className="btn-ghost btn-sm" onClick=${() => select({ place, key: null })}>
        ${history ? '최신 기록 따라가기' : '선택 해제'}
      </button>
    </div>`}
    ${focus ? html`<${Selected} scene=${scene} row=${focus} select=${select} />`
      : html`<p role="status">${district.state !== 'ready' ? report(district, place)
        : pick.key ? '선택한 기록은 지금 이 목록에서 확인할 수 없습니다.' : '현재 표시할 기록이 없습니다.'}</p>`}
    ${pick.compareTo && focus && (later ? html`<div className="wl-selected">
      <small>같은 기억의 후속 변경 · ${later.line} ${timestamp(later)}</small>
      <h3>${later.title}</h3>
      <a href=${later.href}>후속 변경 원문 →</a>
    </div>` : html`<p role="status">비교하던 후속 변경을 이 기간에 확인할 수 없습니다.</p>`)}
    ${(rows.length > 1 || (!focus && rows.length > 0)) && html`<ol className="wl-queue">
      ${rows.slice(0, count).map(row => html`<li key=${row.key}>
        <button type="button" aria-pressed=${focus === row} onClick=${() => select(choose(row))}>
          <span>${row.title}</span>
          <small>${row.line} ${timestamp(row)}</small>
        </button>
      </li>`)}
    </ol>`}
    ${count < rows.length && html`<button type="button" className="btn-ghost btn-sm"
      onClick=${() => setCount(count + PAGE)}>기록 더 보기</button>`}
  </section>`
}
