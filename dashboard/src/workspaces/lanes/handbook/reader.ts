import { useId, useLayoutEffect, useRef, useState, type KeyboardEvent, type MouseEvent, type SyntheticEvent } from 'react'
import { MarkdownContent } from '../../../components/common/markdown-renderer'
import { html } from '../../../lib/html'
import { isSubmitEnter } from '../../../lib/keyboard'
import { patchbayManualPath, patchbayPracticePath, type PatchbayPractice } from '../../../routes/paths'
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

function TryHere({ topic, choose }: { readonly topic: Topic; readonly choose: Choose }) {
  const [revision, reset] = useState(0)
  const go = (id: Topic, label: string) => html`
    <button type="button" className="pb-btn" onClick=${() => choose(id)}>${label} →</button>
  `
  const sample = () => {
    switch (topic) {
      case 'rack': return html`<${Wiring} />`
      case 'judges': return html`<${SplitExample} />`
      case 'approval': return html`<${Rack} next=${go('trace', '승인 기록 따라가기')} />`
      case 'trace': return html`<${Trace} next=${go('approval', '예시 승인 규칙 보기')} />`
      default: return null
    }
  }
  switch (topic) {
    case 'start':
      return html`
        <${PracticeLinks} ids=${['course-1', 'example']} />
        <div className="pb-book-launch">
          ${go('rack', '여기서 한 가닥 잇기')}
          ${go('approval', '공용 승인 규칙')}
          ${go('judges', '작업별 심판 체험')}
          ${go('trouble', '문제 해결')}
        </div>
      `
    case 'studio': return html`<${PracticeLinks} ids=${['it-studio']} />`
    case 'tools': return html`<${PracticeLinks} ids=${['course-2']} />`
    case 'toml': return html`<${FileExamples} />`
    case 'resources': return html`
      <${PracticeLinks} ids=${['course-1', 'course-2', 'example', 'it-studio']} />
      <div className="pb-book-launch">
        ${go('rack', '한 가닥 잇기')}${go('approval', '승인 규칙')}${go('judges', '작업 분리')}${go('trace', '신호 추적')}
      </div>
    `
    case 'overlap': return go('judges', '한 작업만 분리해 보기')
    case 'delivery': return go('rack', '검수팀이 바쁠 때 시험하기')
    case 'trouble': return go('trace', '기록에서 막힌 곳 찾기')
    case 'channel': return go('approval', '마지막 답장과 도구 게시 비교하기')
    default: {
      const exercise = sample()
      return exercise && html`
        <section className="pb-book-example" aria-label="예시로 실습">
          <div className="pb-book-launch">
            <strong>여기서 해보기</strong>
            <span>예시 데이터 · 장을 떠나면 초기화됩니다.</span>
            <button className="pb-btn" type="button" onClick=${() => reset(n => n + 1)}>예시 초기화</button>
          </div>
          <div className="pb-lessons" key=${revision}>${exercise}</div>
        </section>
      `
    }
  }
}

// Keep links usable both when browsing the Markdown files and in a reader on top of unsaved work.
const chapterLinks = new Map(chapters.map(({ id }) => [`${id}.md`, { href: `#${patchbayManualPath(id)}` }]))
const searchable = (text: string) => text.normalize().toLowerCase().replace(/\s+/g, '')
const index = chapters.map((chapter, i) => {
  const number = String(i + 1).padStart(2, '0')
  const text = searchable([number, chapter.title, chapter.lead, ...chapter.route, chapter.body, chapter.id === 'toml' ? fileIndex : ''].join(' '))
  return { chapter, number, text }
})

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
  const focusPage = useRef(false)
  const pos = index.findIndex(item => item.chapter.id === selected)
  const current = index[pos]
  const term = searchable(query)
  const matches = term ? index.filter(item => item.text.includes(term)) : index
  const toc = expanded || !!term
  const readFromTop = () => {
    article.current?.focus({ preventScroll: true })
    if (article.current) article.current.scrollTop = 0
  }
  const choose: Choose = id => {
    show(false)
    search('')
    if (id === selected) {
      if (toc) focusPage.current = true
      else readFromTop()
    } else if (onNavigate) onNavigate(patchbayManualPath(id))
    else setLocal(id)
  }
  useLayoutEffect(() => {
    if (last.current !== selected) {
      last.current = selected
      show(false)
      search('')
      focusPage.current = true
    }
    if (focusPage.current && !toc) {
      focusPage.current = false
      readFromTop()
    }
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
              placeholder="제목·본문 검색" value=${query} onKeyDown=${submit}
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
            <ol className="pb-book-flow" aria-label="배선 예시">
              ${current.chapter.route.map((label, i) => html`<li key=${i}>${label}</li>`)}
            </ol>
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
