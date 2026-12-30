import { useId, useLayoutEffect, useRef, useState, type KeyboardEvent, type MouseEvent, type ReactNode, type SyntheticEvent } from 'react'
import { MarkdownContent } from '../../../components/common/markdown-renderer'
import { html } from '../../../lib/html'
import { isSubmitEnter } from '../../../lib/keyboard'
import { patchbayCoursePath, patchbayManualPath, patchbayPracticePath, type PatchbayPractice } from '../../../routes/paths'
import { ShellIcon } from '../../../shell/icons'
import { Rack, Trace } from './approval'
import { chapters, type Chapter, type Topic } from './chapters'
import { FileExamples, fileIndex } from './files'
import { SplitExample } from './split'
import { Wiring } from './wiring'
import './examples.css'
import './reader.css'

type Choose = (id: Topic) => void
const practiceNames: Record<PatchbayPractice, string> = {
  'course-1': '코스 1 · 두 선 잇기',
  'course-2': '코스 2 · 도구 감지',
  example: '완성 예시',
  'it-studio': 'IT 개발·배포',
}

function PracticeLinks({ ids }: { readonly ids: readonly PatchbayPractice[] }) {
  return html`<div className="pb-book-launch">
    ${ids.map(id => html`
      <a className="pb-btn" key=${id} href=${`#${patchbayPracticePath(id)}`} target="_blank" rel="noopener noreferrer">
        ${practiceNames[id]} ↗
      </a>
    `)}
    <span>새 탭에서 실습 · 저장 안 됨</span>
  </div>`
}

function lesson(label: string, id?: '01' | '55' | '83') {
  return html`<a className="pb-btn" href=${'#' + patchbayCoursePath(id)} target="_blank" rel="noopener noreferrer">${label} ↗</a>`
}

function TryHere({ topic, choose }: { readonly topic: Topic; readonly choose: Choose }) {
  const [revision, reset] = useState(0)
  const go = (id: Topic, label: string) => html`
    <button type="button" className="pb-btn" onClick=${() => choose(id)}>${label} →</button>
  `
  const sample = (exercise: ReactNode) => html`
    <section className="pb-book-example" aria-label="예시로 실습">
      <div className="pb-book-launch">
        <span>연습용 · 장을 떠나면 초기화</span>
        <button className="pb-btn" type="button" onClick=${() => reset(n => n + 1)}>예시 초기화</button>
      </div>
      <div className="pb-lessons" key=${revision}>${exercise}</div>
    </section>
  `
  switch (topic) {
    case 'rack': return sample(html`<${Wiring} />`)
    case 'judges': return sample(html`<${SplitExample} />`)
    case 'approval': return sample(html`<${Rack} next=${go('trace', '승인 기록 따라가기')} />`)
    case 'trace': return sample(html`<${Trace} next=${go('approval', '예시 승인 규칙 보기')} />`)
    case 'start':
      return html`
        <${PracticeLinks} ids=${['course-1', 'example']} />
        <div className="pb-book-launch">
          ${go('rack', '한 가닥 잇기')}
          ${go('approval', '공용 승인 규칙')}
          ${go('judges', '작업별 심판')}
          ${go('trouble', '문제 해결')}
        </div>
      `
    case 'studio': return html`<${PracticeLinks} ids=${['it-studio']} />`
    case 'tools': return html`<${PracticeLinks} ids=${['course-2']} />`
    case 'toml': return html`<${FileExamples} />`
    case 'recipes': return html`
      <div className="pb-book-launch">
        ${lesson('01 계약 검토 강좌', '01')}${lesson('55 코드 검수 강좌', '55')}
        ${lesson('83 출처 추적 강좌', '83')}${lesson('강좌 전체 보기')}
        <span>가상 명단 · 새 탭에서 실습</span>
      </div>
    `
    case 'resources': return html`
      <${PracticeLinks} ids=${['course-1', 'course-2', 'example', 'it-studio']} />
      <div className="pb-book-launch">
        ${go('rack', '한 가닥 잇기')}${go('approval', '승인 규칙')}${go('judges', '작업 분리')}${go('trace', '신호 추적')}
        ${lesson('패치베이 강좌')}
      </div>
    `
    case 'overlap': return go('judges', '한 작업만 분리해 보기')
    case 'delivery': return go('rack', '검수팀이 바쁠 때 시험하기')
    case 'trouble': return go('trace', '기록에서 막힌 곳 찾기')
    case 'channel': return go('approval', '마지막 답장과 도구 게시 비교하기')
    default: return null
  }
}

// Keep links usable both when browsing the Markdown files and in a reader on top of unsaved work.
const chapterLinks = new Map(chapters.map(({ id }) => [`${id}.md`, { href: `#${patchbayManualPath(id)}` }]))
const searchable = (text: string) => text.normalize().toLowerCase().replace(/[\s*`]+/g, '')
const index = chapters.map((chapter, i) => {
  const number = String(i + 1).padStart(2, '0')
  const text = searchable([number, chapter.title, chapter.lead, ...chapter.route, chapter.body, chapter.id === 'toml' ? fileIndex : ''].join(' '))
  return { chapter, number, title: searchable(chapter.title), text }
})

// A chapter's own number and title should win over an earlier cross-reference.
function matchingChapters(term: string, addressed: Topic | undefined) {
  if (!term) return index
  const direct: typeof index = []
  const mentions: typeof index = []
  for (const item of index) {
    if (item.chapter.id === addressed || item.title.includes(term)) direct.push(item)
    else if (item.text.includes(term)) mentions.push(item)
  }
  return [...direct, ...mentions]
}

// A search hit can be far below the interactive example or inside a closed TOML file.
// Scroll only the page, never the work behind the dialog.
function readPage(page: HTMLElement | null, term: string) {
  if (!page) return
  page.focus({ preventScroll: true })
  page.scrollTop = 0
  page.querySelector('[data-match]')?.removeAttribute('data-match')
  if (!term) return
  const sections = page.querySelectorAll<HTMLElement>(
    ':scope > h2, .pb-book-lead, .pb-book-file, .pb-book-text :is(h3, h4, p, li, tr, pre)',
  )
  const hit = [...sections].find(node => searchable(node.textContent ?? '').includes(term))
  if (!hit || hit.matches('h2, .pb-book-lead')) return
  if (hit instanceof HTMLDetailsElement) hit.open = true
  hit.setAttribute('data-match', '')
  page.scrollTop = hit.getBoundingClientRect().top - page.getBoundingClientRect().top - 12
}

export function Handbook({ first, onNavigate }: {
  readonly first: string
  /** Only the standalone page navigates. The modal keeps the current rack address intact. */
  readonly onNavigate?: (path: string) => void
}) {
  const [local, setLocal] = useState(first)
  const selected = onNavigate ? first : local
  const [query, search] = useState('')
  const [expanded, show] = useState(false)
  const asideId = useId()
  const input = useRef<HTMLInputElement>(null)
  const article = useRef<HTMLElement>(null)
  const last = useRef(selected)
  const contents = useRef<HTMLElement>(null)
  const requested = useRef<{ id: Topic; term: string } | null>(null)
  const pos = index.findIndex(item => item.chapter.id === selected)
  const current = index[pos]
  const term = searchable(query)
  const number = /^(\d{1,2})장?$/.exec(term)
  const addressed = number ? index[Number(number[1]) - 1]?.chapter.id : undefined
  const matches = matchingChapters(term, addressed)
  const toc = expanded || !!term
  const choose: Choose = id => {
    requested.current = { id, term: addressed === id ? '' : term }
    show(false)
    search('')
    if (id === selected) {
      if (!toc) {
        requested.current = null
        readPage(article.current, '')
      }
    } else if (onNavigate) onNavigate(patchbayManualPath(id))
    else setLocal(id)
  }
  useLayoutEffect(() => {
    const changed = last.current !== selected
    if (changed && toc) {
      show(false)
      search('')
      return
    }
    const target = requested.current
    if (!changed && (toc || target?.id !== selected)) return
    last.current = selected
    requested.current = null
    readPage(article.current, target?.id === selected ? target.term : '')
  }, [selected, toc])
  useLayoutEffect(() => {
    const nav = contents.current
    if (!nav) return
    const item = nav.querySelector<HTMLElement>('[aria-current]')
    nav.scrollTop = term || !item ? 0 : Math.max(0, item.offsetTop - nav.clientHeight / 2)
  }, [term, selected, expanded])
  const followChapter = (event: MouseEvent<HTMLElement>) => {
    if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return
    const href = event.target instanceof Element ? event.target.closest('.pb-book-text a')?.getAttribute('href') : null
    if (!href) return
    const chapter = chapters.find(({ id }) => chapterLinks.get(`${id}.md`)?.href === href)
    if (chapter) {
      event.preventDefault()
      choose(chapter.id)
    }
  }
  const submit = (event: KeyboardEvent<HTMLInputElement>) => {
    if (!isSubmitEnter(event) || event.repeat || !term) return
    event.preventDefault()
    if (matches[0]) choose(matches[0].chapter.id)
  }
  const page = (chapter: Chapter | undefined, label: string) => chapter && html`
    <button className="pb-btn" type="button" onClick=${() => choose(chapter.id)}>${label} · ${chapter.title}</button>
  `
  return html`
    <div className="pb-book" data-testid="pb-handbook">
      <div className="pb-book-grid" data-contents=${toc}>
        <div className="pb-book-search">
          <button className="pb-btn pb-book-toggle" type="button" aria-expanded=${toc} aria-controls=${asideId}
            onClick=${() => { search(''); show(!toc) }}>목차</button>
          <label>
            <${ShellIcon} name="search" size=${16} />
            <input type="search" aria-label="매뉴얼 검색" ref=${input}
              placeholder="장 번호·제목·본문 검색" value=${query} onKeyDown=${submit}
              onInput=${(event: SyntheticEvent<HTMLInputElement>) => search(event.currentTarget.value)} />
          </label>
          ${query && html`<button className="pb-btn" type="button" onClick=${() => { search(''); show(true); input.current?.focus() }}>지우기</button>`}
        </div>
        <nav className="pb-book-contents" ref=${contents} id=${asideId} aria-label="매뉴얼 목차">
          ${term && html`<p role="status">${matches.length ? `${matches.length}개 장에서 찾았습니다.` : '일치하는 장이 없습니다. 다른 말로 찾아보세요.'}</p>`}
          ${matches.map(({ chapter, number }) => html`
            <button type="button" key=${chapter.id} data-chapter=${chapter.id}
              aria-current=${selected === chapter.id ? 'page' : undefined}
              onClick=${() => choose(chapter.id)}>
              <span className="mono">${number}</span>${chapter.title}
            </button>
          `)}
        </nav>
        <article className="pb-book-page" tabIndex=${-1} ref=${article} onClick=${followChapter} data-reading=${current?.chapter.id}
          aria-label=${current?.chapter.title ?? '장을 찾을 수 없습니다.'}>
          ${current ? html`
            <div className="pb-book-number">
              <span className="tnum">${current.number} / ${chapters.length}</span>
              ${!onNavigate && html`
                <a href=${`#${patchbayManualPath(current.chapter.id)}`} target="_blank" rel="noopener noreferrer">이 장을 새 탭에서 읽기 ↗</a>
              `}
            </div>
            <h2>${current.chapter.title}</h2>
            <p className="pb-book-lead">${current.chapter.lead}</p>
            ${current.chapter.route.length > 0 && html`<ol className="pb-book-flow" aria-label="배선 예시">
              ${current.chapter.route.map((label, i) => html`<li key=${i}>${label}</li>`)}
            </ol>`}
            <${TryHere} key=${current.chapter.id} topic=${current.chapter.id} choose=${choose} />
            <${MarkdownContent} key=${`body-${current.chapter.id}`} document linkRewrites=${chapterLinks} text=${current.chapter.body} class="pb-book-text" />
            <div className="pb-book-turn">
              ${page(chapters[pos - 1], '이전')}${page(chapters[pos + 1], '다음')}
            </div>
          ` : html`
            <p role="alert">이 주소의 장을 찾지 못했습니다. 목차에서 다시 고르세요.</p>
            ${page(chapters[0], '처음부터')}
          `}
        </article>
      </div>
    </div>
  `
}
