import { useEffect, useRef, useState, type ChangeEvent, type KeyboardEvent } from 'react'
import { CopyIdButton } from '../../../components/common/short-id'
import { sessionEpoch } from '../../../core/auth'
import { subscribeObserverResync } from '../../../core/observer'
import { NAV_SUBTAB_COPY, resolveCopy } from '../../../lib/copy'
import { formatDateTimeKo } from '../../../lib/format-time'
import { html } from '../../../lib/html'
import { PICTURE_IDS, PICTURE_NAMES, pictureId, type PictureId } from '../../../lib/picture-names'
import { pictureChoice, reducedMotion } from '../../../lib/user-prefs'
import { useDisplayedPicture } from '../../../lib/workspace-picture'
import { ROUTE } from '../../../routes/paths'
import type { WorkspaceViewProps } from '../../types'
import { useSnapshot } from '../use-snapshot'
import { Proceedings } from './proceedings'
import { pagePath, readBook, type Book, type Edition } from './world-constitution'
import './book.css'

type Navigation = Pick<WorkspaceViewProps, 'route' | 'onNavigate'>

// Shared by the front board, the running head and the leaf turning over.
function Imprint() {
  return html`<svg className="cb-imprint" viewBox="0 0 160 52" aria-hidden="true" fill="none"
    stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" strokeLinejoin="round">
    <path d="M3 32h30l6-6 6 6h12m46 0h12l6-6 6 6h30M20 37h22m76 0h22M57 25q13-2 23 7 10-9 23-7v17q-13-1-23 6-10-7-23-6zM80 32v16"/>
    <path d="M73 25v-8h14v8M80 2c1 4 6 5 4 10-1 4-8 4-8-1 0-3 4-6 4-9Z" fill="currentColor"/>
    <path d="M65 11l4 4m26-4-4 4m-29 4 5 1m31-1-5 1"/>
  </svg>`
}

function ArticleText({ page, label }: { page: Edition; label: string }) {
  const { article } = page
  return html`<section className="cb-paper cb-left" aria-label="조문">
    <div className="cb-landscape" aria-hidden="true"></div>
    <${Imprint} />
    <h2>${label}</h2>
    <p className="cb-article">${article.text}</p>
    <footer>
      <b>${article.author}</b> · <time>${formatDateTimeKo(article.writtenAt)}</time>
      <div className="cb-line"><code>${article.articleId}</code>
        <${CopyIdButton} what="조항 ID" value=${article.articleId} />
      </div>
    </footer>
  </section>`
}

function Contents({ book, pages, page, open }: {
  book: Book; pages: readonly Edition[]; page?: Edition; open: (row: Edition) => void
}) {
  const [query, setQuery] = useState('')
  const contents = useRef<HTMLDetailsElement>(null)
  const term = query.trim().toLocaleLowerCase()
  const results = pages.filter(({ sequence, by, article, reason }) => {
    const end = book.endedBy.get(sequence)
    return [by, article.author, article.text, article.articleId, reason, end?.by, end?.reason]
      .some(value => value?.toLocaleLowerCase().includes(term))
  })
  return html`<details className="cb-contents" ref=${contents}>
    <summary>목차</summary>
    <input type="search" aria-label="조항 찾기" placeholder="조문, 작성자, 사유, ID" value=${query}
      onChange=${(event: ChangeEvent<HTMLInputElement>) => setQuery(event.currentTarget.value)} />
    <ol className="cb-index">
      ${results.map(row => html`<li key=${row.sequence}>
        <button type="button" aria-current=${page === row ? 'page' : undefined}
          onClick=${() => {
            if (contents.current) contents.current.open = false
            open(row)
          }}>
          <b>${row.article.author}</b> · ${row.article.text}
        </button>
      </li>`)}
    </ol>
    ${results.length === 0 && html`<p role="status">이 목차에서 찾은 조항이 없습니다.</p>`}
  </details>`
}

function locationIn(book: Book, { entityId, query }: Navigation['route']) {
  // An old link names both coordinates. A different edition is not a
  // substitute when the original can no longer be read.
  const requested = entityId !== undefined || query.record !== undefined
  const matches = (row: Edition) => row.article.articleId === entityId
    && (query.record === undefined || String(row.sequence) === query.record)
  const found = requested ? book.current.find(matches) ?? book.archive.find(matches) : undefined
  const past = found ? book.archive.includes(found) : query.shelf === 'past'
  const pages = past ? book.archive : book.current
  const page = requested ? found : pages[0]
  const index = page ? pages.indexOf(page) : -1
  return { requested, pages, page, index, past }
}

function Reader({ book, route, onNavigate, artwork }: Navigation & { book: Book; artwork: PictureId | null }) {
  const { requested, pages, page, index, past } = locationIn(book, route)
  const { ledger } = book
  const [closed, fold] = useState(false)
  const [turn, setTurn] = useState<'next' | 'back' | 'open'>('open')
  const ribbon = useRef<HTMLDivElement>(null)
  const cover = useRef<HTMLButtonElement>(null)
  const chamber = useRef<HTMLElement>(null)
  const root = ROUTE.knowledgeConstitution
  const previous = pages[index - 1]
  const next = page ? pages[index + 1] : undefined
  const label = past ? '지난 문안' : '현행 조항'
  const folio = `${label} · ${index + 1} / ${pages.length}`
  // Links from a previous edition or a seat can be several screens below
  // the heading. Keep the new text within reach when following those too.
  useEffect(() => {
    const target = closed ? cover.current : ribbon.current
    target?.scrollIntoView?.({ block: 'nearest' })
  }, [page?.sequence, closed])
  function open(row: Edition) {
    setTurn(pages.indexOf(row) < index ? 'back' : 'next')
    fold(false)
    onNavigate(pagePath(row))
  }
  function shelf(archive: boolean) {
    setTurn('open')
    fold(false)
    onNavigate(archive ? `${root}?shelf=past` : root)
  }
  function turnPage(event: KeyboardEvent<HTMLElement>) {
    if (closed || event.defaultPrevented || event.ctrlKey || event.metaKey || event.altKey
      || (event.target instanceof Element && event.target.closest('input, select, textarea, details'))) return
    const target = event.key === 'ArrowLeft' ? previous : event.key === 'ArrowRight' ? next : null
    if (target) {
      event.preventDefault()
      open(target)
    }
  }
  return html`<section aria-label="헌법 열람" className="cb-reader" onKeyDown=${turnPage}>
    ${ledger.unreadableLines.length > 0 && html`<p role="alert">읽지 못한 원장 행 · ${ledger.unreadableLines.join(', ')}</p>`}
    ${ledger.isolatedLines.length > 0 && html`<details>
      <summary>기록 주체를 확인할 수 없어 보류한 기록 · ${ledger.isolatedLines.length}건</summary>
      <p>해당 기록은 제정이나 철회의 근거로 쓰지 않습니다. 원장 행 · ${ledger.isolatedLines.join(', ')}</p>
    </details>`}
    ${ledger.restricted && html`<p role="status">읽기 권한이 있는 기록만 표시합니다.</p>`}
    <div className="cb-controls" ref=${ribbon}>
      <div className="cb-line">
        <button type="button" aria-pressed=${!past} onClick=${() => shelf(false)}>현행 ${book.current.length}</button>
        <button type="button" aria-pressed=${past} onClick=${() => shelf(true)}>지난 문안 ${book.archive.length}</button>
        ${page && html`<button type="button" onClick=${() => { setTurn('open'); fold(!closed) }}>${closed ? '펼치기' : '표지 보기'}</button>`}
      </div>
      ${page && !closed && html`<nav className="cb-line" aria-label="조항 넘기기">
        <button type="button" aria-label="이전 조항" aria-disabled=${!previous} onClick=${() => previous && open(previous)}>←</button>
        <span aria-live="polite" aria-atomic="true">${folio}</span>
        <button type="button" aria-label="다음 조항" aria-disabled=${!next} onClick=${() => next && open(next)}>→</button>
      </nav>`}
    </div>
    ${pages.length > 0 && html`<div className="cb-tools">
      <${Contents} key=${page?.sequence ?? 'missing'} book=${book} pages=${pages} page=${page} open=${open} />
      ${page && !closed && html`<button type="button" className="btn-ghost" onClick=${() => {
        chamber.current?.focus({ preventScroll: true })
        chamber.current?.scrollIntoView?.({ block: 'start' })
      }}>촛불 의석 ↓</button>`}
    </div>`}
    ${!page ? html`<p role="status" className="cb-empty">
      ${requested ? '지정한 조항의 이 판본을 읽을 수 없습니다.' : past ? '보관된 이전 문안이 없습니다.' : '현재 열람할 수 있는 조항이 없습니다.'}
    </p>` : closed ? html`
      <button type="button" ref=${cover} className="cb-cover" onClick=${() => fold(false)}>
        <span>${artwork ? PICTURE_NAMES[artwork].ko : 'MASC'}</span>
        <strong>${resolveCopy(NAV_SUBTAB_COPY.constitution)}</strong>
        <${Imprint} />
        <span>${folio} 펼치기</span>
      </button>` : html`
      <article className="cb-spread" data-turn=${turn} tabIndex="0"
        aria-label=${folio} aria-keyshortcuts="ArrowLeft ArrowRight">
        <${ArticleText} key=${`text-${page.sequence}`} page=${page} label=${folio} />
        <${Proceedings} key=${`evidence-${page.sequence}`} book=${book} page=${page} chamber=${chamber} />
        <div key=${`leaf-${page.sequence}`} className="cb-leaf" aria-hidden="true"><${Imprint} /></div>
      </article>`}
  </section>`
}

function Volume(props: Navigation) {
  const [result, refresh] = useSnapshot<Book>(readBook)
  useEffect(() => subscribeObserverResync(refresh), [refresh])
  const [override, choose] = useState(() => pictureId(props.route.query.picture))
  const { artwork } = pictureChoice(override)
  useDisplayedPicture(artwork)
  return html`<div className="kn-scroll-body cb-root" data-illustration=${artwork ?? undefined} data-motion=${!reducedMotion.value}>
    <header className="cb-header">
      <div><h1>${resolveCopy(NAV_SUBTAB_COPY.constitution)}</h1><p>Keeper들이 함께 정한 규범입니다. 각 Keeper는 다음 턴에 현행 조항을 읽습니다.</p></div>
      <div className="cb-line">
        <select aria-label="헌법 장정" value=${override ?? ''}
          onChange=${(event: ChangeEvent<HTMLSelectElement>) => choose(pictureId(event.currentTarget.value))}>
          <option value="">대시보드 테마</option>
          ${PICTURE_IDS.map(id => html`<option key=${id} value=${id}>${PICTURE_NAMES[id].ko}</option>`)}
        </select>
        <button type="button" className="btn-ghost" onClick=${refresh}>원장 다시 읽기</button>
      </div>
    </header>
    ${result.kind === 'value' ? html`<${Reader} book=${result.data} artwork=${artwork} ...${props} />`
      : result.kind === 'loading' ? html`<p role="status">원장을 읽고 있습니다…</p>`
      : html`<p role="alert">헌법 원장을 읽지 못했습니다. 열람 권한과 서버 상태를 확인해 주세요.</p>`}
  </div>`
}

export function ConstitutionBook(props: WorkspaceViewProps) {
  return html`<${Volume} key=${sessionEpoch.value} ...${props} />`
}
