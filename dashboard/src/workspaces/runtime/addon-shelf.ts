import { useState, type ReactNode } from 'react'
import { html } from '../../lib/html'
import { calendarDayUtc, formatTimestampKo, unixSecondsToDate } from '../../lib/format-time'
import { isRecord } from '../../lib/type-guards'
import type { Library } from './addon-library'
import { WorkshopReference, mayRead } from './addon-workshop-reference'
import { HoldRunOrder } from './addon-workshop-replan'
import type { QuestionTarget } from './addon-workshop-request'

const works = ['making', 'waiting', 'paused', 'stopped', 'sent'] as const
type Work = typeof works[number]
const workNames: Record<Work, string> = { making: '만드는 중', waiting: '내 답을 기다림', paused: '보류', stopped: '멈춤', sent: '공개 목록에 없음' }

interface ShelfItem {
  readonly id: string
  readonly key: string | null
  readonly run: string | null
  readonly title: string
  /** What the page was asked for as, when it is published under another name. */
  readonly asked: string | null
  readonly published: boolean
  readonly work: Work | null
  readonly headline: string | null
  /** The last day something happened to the page, on the viewer's calendar: YYYY-MM-DD. */
  readonly day: string | null
  readonly workedAt: number | null
}
interface Shelf {
  readonly space: string
  readonly observedAt: number
  readonly items: readonly ShelfItem[]
}

const text = (value: unknown) => typeof value === 'string' && value.trim() ? value : null
function dayOf(at: number): string | null {
  const date = unixSecondsToDate(at)
  const year = date.getFullYear()
  if (!Number.isFinite(year) || year < 0 || year > 9999) return null
  return [year, date.getMonth() + 1, date.getDate()].map((part, i) => String(part).padStart(i ? 2 : 4, '0')).join('-')
}

function itemOf(raw: unknown): ShelfItem | null {
  if (!isRecord(raw) || typeof raw.published !== 'boolean') return null
  const key = text(raw.key), run = text(raw.run), title = text(raw.title), id = key ?? run
  const stated = raw.work ?? null
  const work = works.find(value => value === stated) ?? null
  const workedAt = raw.worked_at ?? null
  const revised = raw.revised ?? null
  if (workedAt !== null && typeof workedAt !== 'number') return null
  if (revised !== null && (typeof revised !== 'string' || !calendarDayUtc(revised))) return null
  if ((raw.key != null && !key) || (raw.run != null && !run)) return null
  if ((raw.asked != null && typeof raw.asked !== 'string') || (raw.headline != null && typeof raw.headline !== 'string')) return null
  // A page is public, or there is a work that says why it is not.
  if (!id || !title || (stated !== null && !work) || (raw.published ? !key : !work || !run)) return null
  const worked = workedAt === null ? null : dayOf(workedAt)
  if (workedAt !== null && !worked) return null
  return { id, key, run, title, asked: text(raw.asked), published: raw.published, work, headline: text(raw.headline), workedAt,
    day: revised && worked ? (revised > worked ? revised : worked) : revised ?? worked }
}

function newestFirst(a: ShelfItem, b: ShelfItem) {
  return (b.day ?? '').localeCompare(a.day ?? '') || (b.workedAt ?? 0) - (a.workedAt ?? 0) || a.title.localeCompare(b.title, 'ko')
}

// One worker's list of the pages of its own space, or null when it offers none.
// A list with an entry that cannot be read is not shown as if it were whole.
export function shelfOf(instanceId: string, rows: readonly Record<string, unknown>[]): Shelf | 'unreadable' | null {
  const sources = rows.flatMap(row => row.kind === 'value' && typeof row.lane_id === 'string' && row.lane_id.startsWith(`${instanceId}/`)
    && isRecord(row.fields) && isRecord(row.fields.shelf) && row.fields.shelf.schema === 'masc.lane.workshop.shelf.v1'
    ? [{ observedAt: row.observed_at, shelf: row.fields.shelf }] : [])
  const [source] = sources
  if (!source) return null
  if (sources.length !== 1 || typeof source.observedAt !== 'number' || !Number.isFinite(unixSecondsToDate(source.observedAt).valueOf())) return 'unreadable'
  const space = text(source.shelf.space)
  if (!space || !Array.isArray(source.shelf.items)) return 'unreadable'
  const items: ShelfItem[] = []
  const seen = new Set<string>()
  const runs = new Set<string>()
  for (const raw of source.shelf.items) {
    const item = itemOf(raw)
    if (!item || seen.has(item.id) || (item.run !== null && runs.has(item.run))) return 'unreadable'
    seen.add(item.id)
    if (item.run !== null) runs.add(item.run)
    items.push(item)
  }
  return { space, observedAt: source.observedAt, items: items.sort(newestFirst) }
}

type Filter = 'all' | 'published' | Work
const filters: readonly Filter[] = ['all', 'published', ...works]
const filterName = (filter: Filter) => filter === 'all' ? '전체' : filter === 'published' ? '공개' : workNames[filter]
const passes = (item: ShelfItem, filter: Filter) => filter === 'all' || (filter === 'published' ? item.published : item.work === filter)

function dayName(day: string) {
  const date = new Date(day)
  return date.toLocaleDateString('ko-KR', {
    timeZone: 'UTC', year: date.getUTCFullYear() === new Date().getFullYear() ? undefined : 'numeric',
    month: 'long', day: 'numeric' })
}

export function ShelfPanel({ shelf, library, target, detail, refresh }: {
  readonly shelf: ReturnType<typeof shelfOf>
  readonly library: Library | null
  readonly target: QuestionTarget
  /** What the work list knows of a run, or null when it has nothing of it any more. */
  readonly detail: (run: string) => ReactNode
  readonly refresh: () => void
}) {
  const [chosen, choose] = useState<Filter>('all')
  const [reading, read] = useState<string | null>(null)
  const [held, setHeld] = useState<{ filter: Filter; ids: readonly string[]; editors: number } | null>(null)
  if (!shelf || shelf === 'unreadable') return html`
    <section className="lw-library" aria-label="내 페이지">
      <h2>내 페이지</h2>
      <div className="lw-row" role="status">
        <p>내 페이지 목록을 아직 읽지 못했습니다.</p>
        <button type="button" className="btn-ghost" onClick=${refresh}>목록 다시 불러오기</button>
      </div>
    </section>`
  const counts = new Map(filters.map(filter => [filter, shelf.items.filter(item => passes(item, filter)).length] as const))
  // While somebody writes to a work, its page keeps its place, also when its state or its day changes.
  const kept = held?.filter === chosen ? held.ids : []
  const place = new Map(kept.map((id, i) => [id, i]))
  const listed = shelf.items.filter(item => place.has(item.id) || passes(item, chosen))
    .sort((a, b) => (place.get(a.id) ?? kept.length) - (place.get(b.id) ?? kept.length))
  function holdOrder() {
    setHeld(previous => previous ? { ...previous, editors: previous.editors + 1 }
      : { filter: chosen, ids: listed.map(item => item.id), editors: 1 })
    return () => setHeld(previous => previous && previous.editors > 1 ? { ...previous, editors: previous.editors - 1 } : null)
  }
  const links = new Map(library?.items.map(item => [item.key, item.href] as const))
  const reader = !!library && mayRead(target, library)
  const article = reading !== null && reader && !!links.get(reading)
  return html`
    <section className="lw-library" aria-label="내 페이지">
      <div className="lw-row">
        <h2>내 페이지</h2>
        <small>${shelf.space} · ${formatTimestampKo(shelf.observedAt)} 기준</small>
      </div>
      ${article && html`<${WorkshopReference} target=${target} library=${library} entry=${reading} close=${() => read(null)} />`}
      <div className="lw-shelf-pages" hidden=${article}>
        <div role="group" aria-label="상태로 골라 보기" className="lw-switch lw-shelf-filter">
          ${filters.filter(value => value === 'all' || value === chosen || counts.get(value)).map(value => html`
            <button key=${value} type="button" aria-pressed=${value === chosen} onClick=${() => choose(value)}>
              ${filterName(value)} <span className="lw-count">${counts.get(value)}</span>
            </button>`)}
        </div>
        ${listed.length === 0 && html`<p>${shelf.items.length === 0 ? '아직 만든 페이지가 없습니다.' : '지금 이 상태인 페이지가 없습니다.'}</p>`}
        ${listed.length > 0 && html`<${HoldRunOrder.Provider} value=${holdOrder}>
        <ul className="lw-library-list lw-shelf">
          ${listed.map(item => {
            const href = item.key !== null && item.published ? links.get(item.key) : null
            return html`
              <li key=${item.id}>
                ${href ? html`<a href=${href} target="_blank" rel="noopener noreferrer" title=${href}>
                  <strong>${item.title}</strong><span aria-hidden="true">↗</span></a>` : html`<strong>${item.title}</strong>`}
                <small data-attention=${item.work === 'waiting' || item.work === 'stopped' || undefined}>
                  ${[item.asked, item.day && dayName(item.day), item.published && '공개',
                    item.published && !href && '원문 주소를 확인하지 못했습니다',
                    item.work && workNames[item.work], item.headline].filter(Boolean).join(' · ')}
                </small>
                ${href && reader && html`<button className="lw-link" type="button" aria-label=${item.title + ' 본문 읽기'}
                  onClick=${() => read(item.key)}>본문 읽기</button>`}
                ${item.run !== null && detail(item.run)}
              </li>`
          })}
        </ul>
        <//>`}
      </div>
    </section>
  `
}
