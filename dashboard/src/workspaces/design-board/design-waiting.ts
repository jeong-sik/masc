/** 「볼 것」: the questions that wait for a person, and below them every design there is. */

import { useEffect, useState } from 'react'
import { formatRelativeTime } from '../../lib/format-time'
import { html } from '../../lib/html'
import { designBoardPath, designQuestionLink, designStoryLink, entityPath, ROUTE } from '../../routes/paths'
import { navigate } from '../../routes/router'
import type { Card, Round } from './design-answers'
import type { Board } from './design-board'
import { faceOf, frameLike, framesOf, picturesIn, shotOf } from './design-frames'
import { Leaf, useNear, useTable } from './design-leaf'
import { DesignStart } from './design-start'
import { troubleIn } from './design-store'

/** The frame in which the question opens: its pictures are here by then. */
const firstFrame = (round: Round) => frameLike(framesOf(round), window.innerWidth)

/** The drafts of one question, clipped together, the way they come to a meeting. */
function Bundle({ board, round, card }: { board: Board; round: Round; card: Card | undefined }) {
  const frame = firstFrame(round)
  return html`
    <a className="db-bundle" href=${`#${designQuestionLink(board.installationId, round)}`}>
      <span className="db-leaves">
        ${round.order.map(draft => html`
          <${Leaf} key=${draft} shelf=${board.shelf} shot=${frame && shotOf(round, draft, frame.name)} />`)}
      </span>
      <strong>${round.question}</strong>
      <span className="db-quiet">
        ${card !== undefined && card.brief !== '' && html`<span>${card.brief}</span>`}
        <span>${round.who} · ${formatRelativeTime(round.at)}</span>
      </span>
    </a>`
}

/** A design by its last draft. */
function Kept({ board: { installationId, shelf }, card: { design, brief, drafts, last, release, at } }: { board: Board; card: Card }) {
  return html`
    <a className="db-bundle" href=${`#${designStoryLink(installationId, design)}`}>
      <span className="db-leaves db-loose"><${Leaf} shelf=${shelf} shot=${faceOf(last)} /></span>
      <strong>${design}</strong>
      <span className="db-quiet">
        ${brief !== '' && html`<span>${brief}</span>`}
        <span>시안 ${drafts}개 · ${formatRelativeTime(at)}</span>
        ${release !== null && html`<span>${release} 내보냄</span>`}
      </span>
    </a>`
}

export function DesignWaiting({ board }: { board: Board }) {
  const { installationId, store, shelf, counter } = board
  const front = store.front.value
  const trouble = troubleIn(front)
  const known = front.kind === 'known' ? front.value : undefined
  const waiting = known?.waiting.filter(counter.waits) ?? []
  const designs = known?.designs ?? []
  const { table, onScroll } = useTable(installationId)
  const [starting, setStarting] = useState(false)

  useEffect(() => store.watchFront(), [store])
  // Those of the questions come whether they are in view or not: whoever opens one finds them there.
  const near = useNear(table, designs.flatMap(({ last }) => faceOf(last)?.picture ?? []))
  const pictures = [...waiting.flatMap(round => picturesIn(round, [firstFrame(round)])), ...near]
  useEffect(() => shelf.want(pictures), [shelf, pictures.join()])

  return html`
    <div ref=${table} className="db-table" onScroll=${onScroll}>
      <header className="db-title">
        <a className="db-sign db-out" href=${`#${entityPath(ROUTE.lanesAddons, installationId)}`} aria-label="플러그인 보기" title="플러그인 보기">
          <svg viewBox="0 0 24 24" aria-hidden="true"><path d="m15 5-7 7 7 7" /></svg>
        </a>
        <h1>볼 것</h1>
        <button type="button" className="db-key db-start-toggle" aria-expanded=${starting}
          onClick=${() => setStarting(!starting)}>
          ${starting ? '요청 접기' : '새 디자인 요청'}
        </button>
      </header>
      ${starting && html`<${DesignStart} board=${board} owners=${designs.map(one => one.owner)} />`}
      ${trouble !== undefined && html`
        <p role="alert">${trouble}</p>
        <button type="button" className="db-key" onClick=${board.refresh}>다시 읽기</button>`}
      ${front.kind === 'unread' && html`<p role="status">물음을 읽고 있습니다.</p>`}
      ${!starting && front.kind === 'known' && front.whole && waiting.length === 0 && html`<p role="status">기다리는 물음이 없습니다.</p>`}
      <div className="db-bundles">
        ${waiting.map(round => html`<${Bundle} key=${round.ask} board=${board} round=${round} card=${known?.cards[round.design]} />`)}
      </div>
      ${designs.length > 0 && html`
        <h2>디자인</h2>
        <div className="db-designs">
          ${designs.map(card => html`<${Kept} key=${card.design} board=${board} card=${card} />`)}
        </div>`}
      ${front.kind === 'known' && !front.whole && trouble === undefined && html`<p role="status">더 있는지 확인하고 있습니다.</p>`}
    </div>`
}

/** A link that knows a question only by its id at the host, from the plugin's own card. */
export function DesignAsked({ board, ask }: { board: Board; ask: string }) {
  const { store, installationId } = board
  const front = store.front.value
  const round = front.kind === 'known' ? front.value.waiting.find(one => one.ask === ask) : undefined
  const place = round && designQuestionLink(installationId, round)

  useEffect(() => store.watchFront(), [store])
  useEffect(() => { if (place !== undefined) navigate(place, { replace: true }) }, [place])

  const trouble = troubleIn(front)
  const say = round !== undefined ? null : trouble ?? (front.kind === 'known' && front.whole ? '이미 닫힌 물음입니다.' : null)
  return html`
    <div className="db-alone">
      ${say === null
        ? html`<p role="status">물음을 읽고 있습니다.</p>`
        : html`
          <p role="alert">${say}</p>
          ${trouble !== undefined && html`<button type="button" className="db-key" onClick=${board.refresh}>다시 읽기</button>`}
          <a className="db-key" href=${`#${designBoardPath(installationId)}`}>볼 것</a>`}
    </div>`
}
