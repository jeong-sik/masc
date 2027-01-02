/** What lies on a table of the board: a question, a design, and a project with designs in it. */

import './design-projects.css'
import { formatRelativeTime } from '../../lib/format-time'
import { html } from '../../lib/html'
import { designProjectLink, designQuestionLink, designStoryLink } from '../../routes/paths'
import type { Card, Drawing, Round } from './design-answers'
import type { Board } from './design-board'
import { faceOf, frameLike, framesOf, narrowestOf, shotOf } from './design-frames'
import { Leaf } from './design-leaf'

/** Use the same frame for the card and the question it opens. */
const firstFrame = (round: Round) => frameLike(framesOf(round), window.innerWidth)

/** The drafts of one question, clipped together, the way they come to a meeting. `away` from its project, it names that. */
export function Bundle({ board, round, card, away = false }: { board: Board; round: Round; card: Card | undefined; away?: boolean }) {
  const frame = firstFrame(round)
  return html`
    <a className="db-bundle" href=${`#${designQuestionLink(board.installationId, round)}`}>
      <span className="db-leaves">
        ${round.order.map(draft => html`
          <${Leaf} key=${draft} shelf=${board.shelf} shot=${frame && shotOf(round, draft, frame.name)} />`)}
      </span>
      <strong>${round.question}</strong>
      <span className="db-quiet">
        ${away && card?.project && html`<b>${card.project}</b>`}
        ${card !== undefined && card.brief !== '' && html`<span>${card.brief}</span>`}
        <span>${round.who} · ${formatRelativeTime(round.at)}</span>
      </span>
    </a>`
}

/** What is told of a design below its name. */
export function About({ card: { project, brief, owner, drafts, last, release, at }, away = false }: { card: Card; away?: boolean }) {
  return html`
    <span className="db-quiet">
      ${away && project !== undefined && html`<b>${project}</b>`}
      ${brief !== '' && html`<span>${brief}</span>`}
      <span>${owner} · 시안 ${drafts}개 · ${formatRelativeTime(at)}</span>
      ${last.state === 'drawing' && html`<span>그리는 중</span>`}
      ${release !== null && html`<span>${release} 내보냄</span>`}
    </span>`
}

/** A design by one of its drafts. */
export function Kept({ board: { installationId, shelf }, design, face, card, away }: {
  board: Board; design: string; face: Drawing; card: Card | undefined; away?: boolean
}) {
  return html`
    <a className="db-bundle" href=${`#${designStoryLink(installationId, design)}`}>
      <span className="db-leaves db-loose"><${Leaf} shelf=${shelf} shot=${faceOf(face)} /></span>
      <strong>${design}</strong>
      ${card !== undefined && html`<${About} card=${card} away=${away} />`}
    </a>`
}

export interface Project { readonly name: string; readonly cards: readonly Card[] }

/** The designs by what they belong to, in the order in which they come. */
export function projectsIn(cards: readonly Card[]): readonly Project[] {
  const projects = new Map<string, Card[]>()
  for (const card of cards) {
    if (card.project === undefined) continue
    const had = projects.get(card.project)
    if (had === undefined) projects.set(card.project, [card])
    else had.push(card)
  }
  return [...projects].map(([name, inside]) => ({ name, cards: inside }))
}

const NAMED_KEEPERS = 2

/** The Keepers that made these designs, first the one that made most of them. */
function keepersOf(cards: readonly Card[]): string {
  const made = new Map<string, number>()
  for (const { owner } of cards) made.set(owner, (made.get(owner) ?? 0) + 1)
  const names = [...made].sort(([, one], [, other]) => other - one).map(([name]) => name)
  const more = names.length - NAMED_KEEPERS
  return `${names.slice(0, NAMED_KEEPERS).join(', ')}${more > 0 ? ` 외 ${more}명` : ''}`
}

const LOOK_OUT = 3

/** A project as a folder: the designs that were drawn last look out of it. `waiting` questions in it have no answer yet. */
export function Folder({ board: { installationId, shelf }, project: { name, cards }, waiting }: { board: Board; project: Project; waiting: number }) {
  return html`
    <a className="db-folder" href=${`#${designProjectLink(installationId, name)}`}>
      <span className="db-sheets">
        ${cards.slice(0, LOOK_OUT).map(({ design, last }) => html`<${Leaf} key=${design} shelf=${shelf} shot=${narrowestOf(last)} />`)}
      </span>
      <span className="db-pocket">
        <strong>${name}</strong>
        <span className="db-quiet">
          <span>디자인 ${cards.length}개</span>
          <span>${keepersOf(cards)}</span>
          <span>${formatRelativeTime(Math.max(...cards.map(({ at }) => at)))}</span>
          ${cards.some(({ last }) => last.state === 'drawing') && html`<span>그리는 중</span>`}
        </span>
        ${waiting > 0 && html`<b className="db-due">고를 것 ${waiting}개</b>`}
      </span>
    </a>`
}
