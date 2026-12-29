import { useId, useMemo, useRef, useState, type ChangeEvent, type KeyboardEvent } from 'react'
import { ChevronDown } from 'lucide-react'
import { daysAhead, formatDateTimeKo, unixSecondsToDate } from '../../../lib/format-time'
import { html } from '../../../lib/html'
import { Passage, readingLabel } from './reading'
import type { Book, Change, Edition } from './world-constitution'

const month = new Intl.DateTimeFormat('ko-KR', { year: 'numeric', month: 'long' })
const date = new Intl.DateTimeFormat('ko-KR', { month: 'long', day: 'numeric' })
const windowDays = 30

// Count each visible ledger move once, including a replacement of several
// texts. Calendar days, the labels and the timestamps all use the same zone.
export function chronicle(records: readonly Change[], asOf: number) {
  const buckets = Array<number>(windowDays).fill(0)
  const recent: Change[] = []
  const months = new Map<string, Change[]>()
  const ordered = records.filter(row => Number.isFinite(unixSecondsToDate(row.at).getTime()))
    .sort((a, b) => b.at - a.at || b.sequence - a.sequence)
  let ahead = 0
  for (const row of ordered) {
    const day = daysAhead(row.at, asOf) + windowDays - 1
    // A slow device clock must not hide a real entry from its month.
    if (row.at > asOf) ahead++
    else if (day >= 0 && day < windowDays) {
      buckets[day] = (buckets[day] ?? 0) + 1
      recent.push(row)
    }
    const key = month.format(unixSecondsToDate(row.at))
    const entries = months.get(key)
    if (entries) entries.push(row)
    else months.set(key, [row])
  }
  return { newest: ordered[0], recent, months, buckets, ahead, days: buckets.filter(n => n > 0).length }
}

function movement(row: Change) {
  if (row.kind === 'REMOVED') return '철회'
  if (row.kind === 'REPLACED') return '개정'
  return row.previous.length ? '수정' : '추가'
}

export function Chronicle({ book, open }: { book: Book; open: (page: Edition) => void }) {
  const { records, restricted, unreadableLines, isolatedLines } = book.ledger
  const { newest, recent, buckets, days, months, ahead } = useMemo(() => chronicle(records, book.readAt), [records, book.readAt])
  const [period, select] = useState('')
  const range = months.get(period) ?? recent
  const [expanded, toggle] = useState(false)
  const control = useRef<HTMLButtonElement>(null)
  const id = useId()
  const top = Math.max(...buckets, 1)
  const incomplete = restricted || unreadableLines.length > 0 || isolatedLines.length > 0
  const count = recent.length ? `중 ${days}일 · ${recent.length}건` : '변경 없음'
  if (!newest) return null
  const latest = unixSecondsToDate(newest.at)
  const last = latest.getFullYear() === unixSecondsToDate(book.readAt).getFullYear()
    ? date.format(latest) : latest.toLocaleDateString('ko-KR')
  function close() {
    toggle(false)
    control.current?.focus({ preventScroll: true })
  }
  return html`<div className="cb-chronicle">
    ${ahead > 0 && html`<p role="status" className="cb-clock">
      기기 시각보다 늦은 기록 ${ahead}건은 최근 30일 집계에서 제외했습니다. 월별 연표에서 확인할 수 있습니다.
    </p>`}
    <button type="button" aria-expanded=${expanded} aria-controls=${expanded ? id : undefined}
      ref=${control} onClick=${() => toggle(!expanded)}>
      <span className="cb-track" aria-hidden="true">
        ${buckets.map((n, i) => html`<i key=${i} data-active=${n > 0}
          style=${{ height: n ? `${Math.max(32, 100 * n / top)}%` : '16%' }}></i>`)}
      </span>
      <span>최근 30일 <b>${count}</b></span>
      <span className="cb-latest">마지막 변경 ${last}</span>
      <span className="cb-reveal">변경 연표 <${ChevronDown} size=${14} aria-hidden="true" /></span>
    </button>
    ${expanded && html`<section id=${id} aria-label="변경 연표" className="cb-entries"
      onKeyDown=${(e: KeyboardEvent) => { if (e.key === 'Escape') close() }}>
      <div className="cb-line">
        <select aria-label="변경 기간" value=${period} onChange=${(e: ChangeEvent<HTMLSelectElement>) => select(e.currentTarget.value)}>
          <option value="">최근 30일 · ${recent.length}건</option>
          ${Array.from(months, ([key, rows]) => html`<option key=${key} value=${key}>${key} · ${rows.length}건</option>`)}
        </select>
        <small>${formatDateTimeKo(book.readAt)} 기준 · ${incomplete ? '열람할 수 있는 기록만 집계했습니다.' : '같은 날의 변경도 한 건씩 셉니다.'}</small>
      </div>
      ${!range.length && html`<p>최근 30일에 읽을 수 있는 변경이 없습니다. 다른 달을 골라 보세요.</p>`}
      <ol key=${period}>
        ${range.map(row => {
          // A repeal opens the exact withdrawn text, even after its ID was reused.
          const sequence = row.article ? row.sequence : row.previous[0]
          const target = sequence === undefined ? undefined : book.byRecord.get(sequence)
          const line = html`<time title=${formatDateTimeKo(row.at)}>${date.format(unixSecondsToDate(row.at))}</time>
            <b>${movement(row)}</b>
            <span className="cb-excerpt">${target ? readingLabel(target.article.text) : '이전 문안 확인 불가 · 철회 기록 보기'}</span>`
          return html`<li key=${row.sequence}>
            ${target ? html`<button type="button" onClick=${() => {
              close()
              open(target)
            }}>${line}</button>` : html`<details>
              <summary>${line}</summary>
              <div className="cb-withdrawal">
                <small>${row.by} · <time>${formatDateTimeKo(row.at)}</time></small>
                ${row.reason ? html`<p><${Passage} text=${row.reason} /></p>` : html`<p>원장에 별도 사유가 없습니다.</p>`}
              </div>
            </details>`}
          </li>`
        })}
      </ol>
    </section>`}
  </div>`
}
