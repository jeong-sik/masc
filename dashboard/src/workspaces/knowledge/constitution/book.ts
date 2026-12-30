import { useEffect, useId, useLayoutEffect, useRef, useState, type ChangeEvent, type KeyboardEvent } from 'react'
import { BookOpen, BookText, ChevronLeft, ChevronRight, Flame, List, RotateCw } from 'lucide-react'
import { sessionEpoch } from '../../../core/auth'
import { subscribeObserverResync } from '../../../core/observer'
import { NAV_SUBTAB_COPY, resolveCopy } from '../../../lib/copy'
import { formatDateTimeKo } from '../../../lib/format-time'
import { html } from '../../../lib/html'
import { isDismissEscape } from '../../../lib/keyboard'
import { PICTURE_NAMES, pictureId, type PictureId } from '../../../lib/picture-names'
import { pictureChoice, reducedMotion } from '../../../lib/user-prefs'
import { useDisplayedPicture } from '../../../lib/workspace-picture'
import { routeAddress } from '../../../routes/router'
import type { WorkspaceViewProps } from '../../types'
import { useSnapshot } from '../use-snapshot'
import { BindingPicker } from './binding'
import { Chronicle } from './chronicle'
import { Proceedings } from './proceedings'
import { LedgerNotes, Passage, readingLabel } from './reading'
import { bindBook, readBook, type Book, type BookSnapshot, type Edition } from './world-constitution'
import './book.css'
import './reading.css'

type Navigation = Pick<WorkspaceViewProps, 'route' | 'onNavigate'>

// Shared by the front board and the running head.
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
    <p className="cb-article"><${Passage} key=${page.sequence} text=${article.text} /></p>
    <footer>
      <div className="cb-signature"><b>${article.author}</b> · <time>${formatDateTimeKo(article.writtenAt)}</time></div>
      <${LedgerNotes} key=${page.sequence} page=${page} />
    </footer>
  </section>`
}

function Contents({ book, pages, page, open }: {
  book: Book; pages: readonly Edition[]; page?: Edition; open: (row: Edition) => void
}) {
  const [query, setQuery] = useState('')
  const [shown, setShown] = useState(false)
  const contents = useRef<HTMLButtonElement>(null)
  const id = useId()
  useEffect(() => {
    setQuery('')
    setShown(false)
  }, [page?.sequence])
  const term = query.trim().toLocaleLowerCase()
  const results = shown ? pages.filter(({ sequence, by, article, reason }) => {
    const end = book.endedBy.get(sequence)
    return [by, article.author, article.text, article.articleId, reason, end?.by, end?.reason,
      ...article.evidence.map(ref => ref.reference)]
      .some(value => value?.toLocaleLowerCase().includes(term))
  }) : []
  function dismiss() {
    setShown(false)
    contents.current?.focus()
  }
  return html`
    <button type="button" className="cb-lookup" ref=${contents} aria-expanded=${shown} aria-controls=${shown ? id : undefined}
      onClick=${() => setShown(!shown)}><${List} size=${16} aria-hidden="true" />목차</button>
    ${shown && html`<section className="cb-contents" id=${id} aria-label="헌법 목차"
      onKeyDown=${(e: KeyboardEvent) => {
        if (!isDismissEscape(e)) return
        e.preventDefault()
        e.stopPropagation()
        dismiss()
      }}>
    <input type="search" aria-label="조항 찾기" placeholder="조문, 작성자, 사유, 근거, ID" value=${query} autoFocus
      onChange=${(event: ChangeEvent<HTMLInputElement>) => setQuery(event.currentTarget.value)} />
    <ol className="cb-index">
      ${results.map(row => html`<li key=${row.sequence}>
        <button type="button" aria-current=${page === row ? 'page' : undefined}
          onClick=${() => {
            dismiss()
            open(row)
          }}>
          <span className="cb-excerpt">${readingLabel(row.article.text)}</span>
          <small>${row.article.author} · <time>${formatDateTimeKo(row.article.writtenAt)}</time></small>
        </button>
      </li>`)}
    </ol>
    ${results.length === 0 && html`<p role="status">이 목차에서 찾은 조항이 없습니다.</p>`}
    </section>`}`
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
  const position = useRef({ index, past, closed })
  const leaf = useRef<HTMLDivElement>(null)
  const ribbon = useRef<HTMLDivElement>(null)
  const cover = useRef<HTMLButtonElement>(null)
  const chamber = useRef<HTMLElement>(null)
  const previous = pages[index - 1]
  const next = page ? pages[index + 1] : undefined
  const label = past ? '지난 문안' : '현행 조항'
  const folio = `${label} · ${index + 1} / ${pages.length}`
  // Animate only a committed move. History links and the arrow buttons can
  // both change pages, and the router may publish the same address twice.
  useLayoutEffect(() => {
    const from = position.current
    position.current = { index, past, closed }
    if (leaf.current && from.index >= 0) {
      if (from.closed) leaf.current.dataset.turn = 'open'
      else if (from.past !== past) leaf.current.dataset.turn = past ? 'back' : 'next'
      else if (from.index !== index) leaf.current.dataset.turn = index < from.index ? 'back' : 'next'
    }
    // A link at the foot of a long discussion must land at the new text
    // before the first paint, without first showing the bottom of that page.
    const target = closed ? cover.current : ribbon.current
    target?.scrollIntoView?.({ block: 'nearest' })
  }, [index, past, closed])
  function open(row: Edition) {
    fold(false)
    onNavigate(book.pathTo(row))
  }
  function shelf(archive: boolean) {
    fold(false)
    onNavigate(book.pathTo(archive ? 'past' : 'current'))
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
    ${ledger.isolatedLines.length > 0 && html`<details className="cb-isolated">
      <summary>보류 기록 · ${ledger.isolatedLines.length}건</summary>
      <p>기록 주체를 확인할 수 없어 제정이나 철회의 근거에서 제외했습니다. 원장 행 · ${ledger.isolatedLines.join(', ')}</p>
    </details>`}
    ${ledger.restricted && html`<p role="status">읽기 권한이 있는 기록만 표시합니다.</p>`}
    <${Chronicle} book=${book} open=${open} />
    <div className="cb-controls cb-ribbon" ref=${ribbon}>
      <div className="cb-line cb-shelves">
        <button type="button" aria-pressed=${!past} onClick=${() => shelf(false)}>현행 ${book.current.length}</button>
        <button type="button" aria-pressed=${past} onClick=${() => shelf(true)}>지난 문안 ${book.archive.length}</button>
      </div>
      ${page && !closed && html`<nav className="cb-line" aria-label="조항 넘기기">
        <button type="button" aria-label="이전 조항" aria-disabled=${!previous} onClick=${() => previous && open(previous)}>
          <${ChevronLeft} size=${19} aria-hidden="true" /></button>
        <span aria-live="polite" aria-atomic="true">${index + 1} / ${pages.length}</span>
        <button type="button" aria-label="다음 조항" aria-disabled=${!next} onClick=${() => next && open(next)}>
          <${ChevronRight} size=${19} aria-hidden="true" /></button>
      </nav>`}
      ${pages.length > 0 && html`<${Contents} book=${book} pages=${pages} page=${page} open=${open} />`}
      ${page && html`<button type="button" className="cb-fold" onClick=${() => fold(!closed)}>
        <${closed ? BookOpen : BookText} size=${16} aria-hidden="true" />${closed ? '펼치기' : '표지 보기'}
      </button>`}
      ${page && !closed && html`<button type="button" className="cb-seats-link" aria-label="촛불 의석" onClick=${() => {
        chamber.current?.focus({ preventScroll: true })
        chamber.current?.scrollIntoView?.({ block: 'start' })
      }}><${Flame} size=${16} aria-hidden="true" />촛불 의석</button>`}
    </div>
    ${!page ? html`<p role="status" className="cb-empty">
      ${requested ? '지정한 조항의 이 판본을 읽을 수 없습니다.' : past ? '보관된 이전 문안이 없습니다.' : '현재 열람할 수 있는 조항이 없습니다.'}
    </p>` : closed ? html`
      <button type="button" ref=${cover} className="cb-cover" onClick=${() => fold(false)}>
        <span>${artwork ? PICTURE_NAMES[artwork].ko : 'MASC'}</span>
        <strong>${resolveCopy(NAV_SUBTAB_COPY.constitution)}</strong>
        <${Imprint} />
        <span>${folio} 펼치기</span>
      </button>` : html`
      <article className="cb-spread" tabIndex="0"
        aria-label=${folio} aria-keyshortcuts="ArrowLeft ArrowRight">
        <${ArticleText} page=${page} label=${folio} />
        <${Proceedings} key=${`evidence-${page.sequence}`} book=${book} page=${page} chamber=${chamber} />
        <div key=${`leaf-${page.sequence}`} ref=${leaf} className="cb-leaf" aria-hidden="true"><${Imprint} /></div>
      </article>`}
  </section>`
}

function Volume(props: Navigation) {
  const [result, refresh] = useSnapshot<BookSnapshot>(readBook)
  useEffect(() => subscribeObserverResync(refresh), [refresh])
  const override = pictureId(props.route.query.picture)
  const { artwork } = pictureChoice(override)
  useDisplayedPicture(artwork)
  function choose(id: PictureId | null) {
    const query = { ...props.route.query }
    if (id === null) delete query.picture
    else query.picture = id
    props.onNavigate(routeAddress({ path: props.route.path, query }))
  }
  return html`<div className="kn-scroll-body cb-root" data-illustration=${artwork ?? undefined} data-motion=${!reducedMotion.value}>
    <header className="cb-header cb-mast">
      <h1>${resolveCopy(NAV_SUBTAB_COPY.constitution)}</h1>
      <div className="cb-line">
        <${BindingPicker} selected=${override} onSelect=${choose} />
        <button type="button" className="btn-ghost" aria-label="원장 다시 읽기" title="원장 다시 읽기"
          onClick=${refresh}><${RotateCw} size=${16} aria-hidden="true" /></button>
      </div>
    </header>
    ${result.kind === 'value' ? html`<${Reader} book=${bindBook(result.data, override)} artwork=${artwork} ...${props} />`
      : result.kind === 'loading' ? html`<p role="status">원장을 읽고 있습니다…</p>`
      : html`<p role="alert">헌법 원장을 읽지 못했습니다. 열람 권한과 서버 상태를 확인해 주세요.</p>`}
  </div>`
}

export function ConstitutionBook(props: WorkspaceViewProps) {
  return html`<${Volume} key=${sessionEpoch.value} ...${props} />`
}
