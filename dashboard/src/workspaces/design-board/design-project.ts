/** A project: its designs, and the foundations and the parts that those have. */

import { useEffect, useRef, useState } from 'react'
import { html } from '../../lib/html'
import { designBoardPath, designDraftLink, designGatherLink, designProjectLink, designStoryLink } from '../../routes/paths'
import type { MeasuredElement, ProjectPage, Shot } from './design-answers'
import type { Board } from './design-board'
import { Bundle, Kept } from './design-cards'
import { narrowestOf, whyNoPicture } from './design-frames'
import { Leaf, received, useNear, useTable } from './design-leaf'
import { DesignStart } from './design-start'
import { latestIn, troubleIn } from './design-store'

type Standing = ProjectPage['designs'][number]
type Foundation = ProjectPage['foundations'][number]
type Part = ProjectPage['parts'][number]

/** What a page shows of a part, where it has it first. The outermost elements of a part share one mark. */
export function boxOf(elements: readonly MeasuredElement[], name: string, page: Pick<Shot, 'width' | 'height'>) {
  const first = elements.find(({ part }) => part === name)
  if (first === undefined) return undefined
  const outer = elements.filter(({ mark }) => mark === first.mark)
  const x = Math.max(0, Math.min(...outer.map(one => one.x))), y = Math.max(0, Math.min(...outer.map(one => one.y)))
  const width = Math.min(page.width, Math.max(...outer.map(one => one.x + one.width))) - x
  const height = Math.min(page.height, Math.max(...outer.map(one => one.y + one.height))) - y
  return width > 0 && height > 0 ? { x, y, width, height } : undefined
}

const HIGHEST_CUTTING = 180

/** A part, cut out of the picture of a page. There is nothing to see where that page does not show it. */
function Cutting({ board: { shelf, elements }, of: { design, draft }, shot, part }: {
  board: Board; of: Standing; shot: Shot; part: string
}) {
  const { frame, picture } = shot
  useEffect(() => { elements.read({ design, draft, frame, picture }) }, [elements, design, draft, frame, picture])
  const measured = elements.of({ design, draft, frame, picture }).value
  const box = measured.kind === 'here' ? boxOf(measured.elements, part, shot) : undefined
  const file = box && received(shelf.picture(picture))
  if (box === undefined) return null
  const share = (length: number, whole: number) => `${100 * length / whole}%`
  return html`
    <span
      className="db-cutting" data-sha=${file?.kind === 'here' ? undefined : picture}
      style=${{ aspectRatio: `${box.width} / ${box.height}`, width: `min(100%, ${box.width}px, ${HIGHEST_CUTTING * box.width / box.height}px)` }}
    >
      ${file?.kind === 'here' && html`
        <img src=${file.url} alt="" draggable=${false} style=${{
          width: share(shot.width, box.width), left: share(-box.x, box.width), top: share(-box.y, box.height),
        }} />`}
    </span>`
}

/** The one design that has it, or how many do. */
function Whose({ board, designs, all }: { board: Board; designs: readonly string[]; all: number }) {
  const [only, ...others] = designs
  if (only !== undefined && others.length === 0) return html`<a href=${`#${designStoryLink(board.installationId, only)}`}>${only}</a>`
  return html`<span>${designs.length === all ? '모든 디자인' : `디자인 ${designs.length}개`}</span>`
}

/** Its specimen is long. So much of it is there until somebody wants to see all. */
function Worn({ board, foundation, all }: { board: Board; foundation: Foundation; all: number }) {
  const { name, about, designs } = foundation
  const [whole, setWhole] = useState(false)
  const missing = whyNoPicture(foundation)
  return html`
    <li>
      <span className="db-leaves db-loose" data-whole=${whole || undefined}>
        <${Leaf} shelf=${board.shelf} shot=${narrowestOf(foundation)} />
      </span>
      ${missing === null
        ? html`<button type="button" className="db-key db-soft" aria-expanded=${whole} onClick=${() => setWhole(!whole)}>${whole ? '접기' : '견본 모두 보기'}</button>`
        : html`<p>${missing}</p>`}
      <strong>${name}</strong>
      ${about !== null && html`<p>${about}</p>`}
      <p className="db-quiet"><${Whose} board=${board} designs=${designs} all=${all} /></p>
    </li>`
}

/** As it is in the design that was drawn last of those that have it. */
function Reused({ board, part: { name, designs, alike }, page }: { board: Board; part: Part; page: ProjectPage }) {
  const from = page.designs.find(({ design }) => designs.includes(design))
  const shot = from && narrowestOf(from)
  return html`
    <li>
      <a href=${from && `#${designDraftLink(board.installationId, from.design, from.draft, { frame: shot?.frame })}`}>
        ${from && shot && html`<${Cutting} board=${board} of=${from} shot=${shot} part=${name} />`}
        <strong>${name}</strong>
      </a>
      <p className="db-quiet">
        <${Whose} board=${board} designs=${designs} all=${page.designs.length} />
        ${!alike && html`<span>디자인마다 다름</span>`}
      </p>
    </li>`
}

const PARTS_AT_FIRST = 8

const HAS = { designs: '디자인', foundations: '바탕', parts: '부품' } as const
type Has = keyof typeof HAS

/** All that is in it. `waiting` are the questions about its designs. */
function Inside({ board, page, name }: { board: Board; page: ProjectPage; name: string }) {
  const { store, counter } = board
  const front = store.front.value
  const known = front.kind === 'known' ? front.value : undefined
  const waiting = known?.waiting.filter(round => counter.waits(round) && known.cards[round.design]?.project === name) ?? []
  const [every, setEvery] = useState(false)
  const heads = useRef(new Map<Has, HTMLElement | null>())
  const here = (['designs', 'foundations', 'parts'] as const).filter(has => page[has].length > 0)
  const head = (has: Has) => html`
    <h2 ref=${(place: HTMLElement | null) => { heads.current.set(has, place) }} tabIndex=${-1}>${HAS[has]} <small>${page[has].length}</small></h2>`
  const parts = every ? page.parts : page.parts.slice(0, PARTS_AT_FIRST)

  return html`
    <nav className="db-jumps" aria-label="이 프로젝트에 있는 것">
      ${here.map(has => html`
        <button key=${has} type="button" className="db-key db-soft" onClick=${() => {
          heads.current.get(has)?.scrollIntoView()
          heads.current.get(has)?.focus({ preventScroll: true })
        }}>${HAS[has]} ${page[has].length}</button>`)}
    </nav>
    <div className="db-within">
      <section>
        ${head('designs')}
        ${waiting.length > 0 && html`
          <div className="db-bundles">
            ${waiting.map(round => html`<${Bundle} key=${round.ask} board=${board} round=${round} card=${known?.cards[round.design]} />`)}
          </div>`}
        <div className="db-designs">
          ${page.designs.map(one => html`<${Kept}
            key=${one.design} board=${board} design=${one.design} face=${one}
            card=${known?.designs.find(({ design }) => design === one.design)}
          />`)}
        </div>
      </section>
      ${here.length > 1 && html`
        <div className="db-shared">
          ${page.foundations.length > 0 && html`
            <section>
              ${head('foundations')}
              <ul>${page.foundations.map((one, place) => html`<${Worn} key=${place} board=${board} foundation=${one} all=${page.designs.length} />`)}</ul>
            </section>`}
          ${page.parts.length > 0 && html`
            <section>
              ${head('parts')}
              <ul>${parts.map(part => html`<${Reused} key=${part.name} board=${board} part=${part} page=${page} />`)}</ul>
              ${parts.length < page.parts.length && html`
                <button type="button" className="db-key db-soft" onClick=${() => setEvery(true)}>부품 ${page.parts.length - parts.length}개 더 보기</button>`}
            </section>`}
        </div>`}
    </div>`
}

export function DesignProject({ board, project: name }: { board: Board; project: string }) {
  const { installationId, store, shelf } = board
  const { table, onScroll } = useTable(designProjectLink(installationId, name))
  const [starting, setStarting] = useState(false)
  const known = store.project(name).value
  const front = store.front.value
  const page = known.kind === 'known' ? known.value : undefined
  const isEmpty = page?.designs.length === 0
  const trouble = troubleIn(known) ?? troubleIn(front)

  useEffect(() => store.watchFront(), [store])
  useEffect(() => store.watchProject(name), [store, name])
  useNear(table, shelf)

  return html`
    <div ref=${table} className="db-table" onScroll=${onScroll}>
      <header className="db-title db-named">
        <a className="db-sign db-back" href=${`#${designBoardPath(installationId)}`} aria-label="볼 것으로 돌아가기" title="볼 것">
          <svg viewBox="0 0 24 24" aria-hidden="true"><path d="m15 5-7 7 7 7" /></svg>
        </a>
        <h1>${name}</h1>
        ${page !== undefined && !isEmpty && html`
          <div>
            <a className="db-key db-soft" href=${`#${designGatherLink(installationId, name)}`}>이름·디자인 바꾸기</a>
            <button type="button" className="db-key" aria-expanded=${starting} onClick=${() => setStarting(!starting)}>
              ${starting ? '요청 접기' : '새 디자인 요청'}
            </button>
          </div>`}
      </header>
      ${starting && front.kind === 'known' && page !== undefined && html`
        <${DesignStart} board=${board} into=${{ project: name, keepers: page.keepers, inside: latestIn(known)?.keepers ?? [] }}
          designs=${front.value.designs.filter(({ project }) => project === name)} />`}
      ${trouble !== undefined && html`
        <p role="alert">${trouble}</p>
        <button type="button" className="db-key" onClick=${board.refresh}>다시 읽기</button>`}
      ${known.kind === 'unread' && html`<p role="status">프로젝트를 읽고 있습니다.</p>`}
      ${isEmpty && html`
        <p role="status">이 프로젝트에는 디자인이 없습니다.</p>
        <a className="db-key" href=${`#${designBoardPath(installationId)}`}>볼 것</a>`}
      ${page !== undefined && !isEmpty && html`<${Inside} board=${board} page=${page} name=${name} />`}
    </div>`
}
