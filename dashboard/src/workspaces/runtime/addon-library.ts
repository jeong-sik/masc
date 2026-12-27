import { useState, type SyntheticEvent } from 'react'
import { WorkshopReference, mayRead, referenceSchema } from './addon-workshop-reference'
import type { QuestionTarget } from './addon-workshop-request'
import { html } from '../../lib/html'
import { formatTimestampKo } from '../../lib/format-time'
import { isRecord } from '../../lib/type-guards'

interface LibraryEntry {
  readonly key: string
  readonly title: string
  readonly en: string | null
  readonly href: string | null
}

export interface Library {
  readonly reader?: boolean
  readonly origin: string
  readonly hostname: string
  readonly observedAt: number
  readonly items: readonly LibraryEntry[]
  readonly published: number
}

// A library is one worker's public snapshot. Do not use another instance's
// rows as suggestions, and never accept markup or a URL from a search result.
export function libraryOf(instanceId: string, rows: readonly Record<string, unknown>[]): Library | null {
  const sources = rows.filter(row => row.kind === 'value' && typeof row.lane_id === 'string'
    && row.lane_id.startsWith(`${instanceId}/`) && isRecord(row.fields)
    && isRecord(row.fields.library) && row.fields.library.schema === 'masc.lane.library.v1')
  const row = sources[0]
  if (sources.length !== 1 || !row || typeof row.observed_at !== 'number' || !Number.isFinite(row.observed_at)
    || !isRecord(row.fields) || !isRecord(row.fields.library)) return null
  const { origin, items } = row.fields.library
  if (typeof origin !== 'string' || !Array.isArray(items)) return null
  let site: URL
  try { site = new URL(origin) } catch { return null }
  if (site.origin !== origin || site.protocol !== 'https:' || site.username || site.password) return null
  const entries: LibraryEntry[] = []
  const seen = new Set<string>()
  let published = 0
  for (const item of items) {
    if (!isRecord(item)) return null
    const { key, title, en, kind } = item
    if (typeof key !== 'string' || !/^@?[a-z0-9][a-z0-9_-]*(?:\/[a-z0-9][a-z0-9_-]*)?$/.test(key)
      || seen.has(key) || typeof title !== 'string' || !title.trim() || (en !== null && typeof en !== 'string')
      || (kind !== 'page' && kind !== 'planned')) return null
    seen.add(key)
    if (kind === 'page') published++
    entries.push({ key, title, en, href: kind === 'page' ? `${origin}/${key}/` : null })
  }
  if (published !== row.fields.pages || entries.length - published !== row.fields.planned) return null
  return { origin, ...(row.fields.library.reader === referenceSchema && { reader: true }), hostname: site.hostname, observedAt: row.observed_at, items: entries, published }
}

const fold = (value: string) => value.normalize('NFC').trim().toLowerCase()
export function matches(library: Library, query: string) {
  const text = fold(query)
  if (!text) return library.items
  const words = text.split(/\s+/u)
  const exact: LibraryEntry[] = [], rest: LibraryEntry[] = []
  for (const item of library.items) {
    const names = [item.title, item.en ?? '', item.key].map(fold)
    if (names.includes(text)) exact.push(item)
    else if (words.every(word => names.some(name => name.includes(word)))) rest.push(item)
  }
  return [...exact, ...rest]
}

interface LibraryPanelProps {
  readonly target?: QuestionTarget
  readonly select?: ((key: string) => void) | null
  readonly library: Library | null
  readonly query: string
  readonly change: (text: string) => void
  readonly refresh: () => void
  readonly draft: ((topic: string) => void) | null
}

export function LibraryPanel({ library, query, change, draft, refresh, target, select }: LibraryPanelProps) {
  const [reading, read] = useState<string | null>(null)
  const reader = !!(target && library && mayRead(target, library))
  const article = reading && reader && library?.items.some(item => item.key === reading && item.href)
  const results = library ? matches(library, query) : []
  return html`
    <section className="lw-library" aria-label="문서 찾아보기">
      <div className="lw-row">
        <h2>먼저 찾아보시겠습니까?</h2>
        ${library && html`<small>공개 ${library.published} · 작성 예정 ${library.items.length - library.published}</small>`}
      </div>
      <input type="search" className="ap-input" placeholder="예: 기어, Gear" value=${query}
        aria-label="문서 제목이나 영문 이름 검색"
        onInput=${(e: SyntheticEvent<HTMLInputElement>) => { change(e.currentTarget.value); read(null) }} />
      ${!library ? html`<div className="lw-row" role="status">
        <p>문서 목록을 읽지 못했습니다. 검색어는 그대로 두었습니다.</p>
        <button type="button" className="btn-ghost" onClick=${refresh}>목록 다시 불러오기</button>
      </div>` : html`
      <div className="lw-row"><span role="status">${query.trim() ? `검색 결과 ${results.length}개` : '전체 목록'}</span>
        <small>${formatTimestampKo(library.observedAt)} 기준</small>
      </div>
      ${!results.length && html`<p>일치하는 제목이 없습니다. 짧은 단어로 다시 찾아보세요.</p>`}
      ${article && html`<${WorkshopReference} target=${target} library=${library} entry=${reading} select=${select} close=${() => read(null)} />`}
      ${!article && results.length > 0 && html`
        <ul className="lw-library-list">
          ${results.map(item => html`
            <li key=${item.key}>
              ${item.href ? html`
                <a href=${item.href} target="_blank" rel="noopener noreferrer" title=${item.href}>
                  <strong>${item.title}</strong><span aria-hidden="true">↗</span>
                </a>` : html`<strong>${item.title} <small>작성 예정</small></strong>`}
              <small>${item.en ?? item.key}</small>
              ${item.href && reader && html`<button className="lw-link" type="button" aria-label=${item.title + ' 본문 읽기'}
                onClick=${() => read(item.key)}>본문 읽기</button>`}
              ${!item.href && draft && html`<button className="lw-link" type="button"
                aria-label=${`${item.title} 질문 작성`} onClick=${() => draft(item.title)}>질문 작성</button>`}
            </li>`)}
        </ul>`}
      <div className="lw-row">
        <small>${reader ? '본문은 여기서 읽고 제목을 누르면 원문이 열립니다.' : '공개 문서는 ' + library.hostname + '에서 열립니다.'}</small>
        ${query.trim() && draft && html`<button type="button" className="btn-ghost"
          onClick=${() => draft(query.trim())}>검색어로 질문 쓰기</button>`}
      </div>
      `}
    </section>
  `
}
