/** One question: its drafts, at the same place of the page. */

import { useEffect, useState } from 'react'
import { html } from '../../lib/html'
import { designBoardPath } from '../../routes/paths'
import type { Round } from './design-answers'
import type { Board } from './design-board'
import { frameLike, framesOf, picturesIn, shotOf } from './design-frames'
import { DesignAlone, DesignFrames, DesignThumbs } from './design-look'
import { DesignStage } from './design-stage'
import { useStand } from './design-stand'
import { roundOf } from './design-store'

function Question({ board, round }: { board: Board; round: Round }) {
  const { installationId, shelf } = board
  const front = board.store.front.value
  const frames = framesOf(round)
  const [frame, setFrame] = useState(() => frameLike(frames, window.innerWidth)?.name ?? '')
  const shots = round.order.flatMap(draft => shotOf(round, draft, frame) ?? [])
  const single = round.order.length === 1

  const tall = Math.max(1, ...shots.map(shot => shot.height))
  const stand = useStand({ count: round.order.length, page: Math.max(1, ...shots.map(shot => shot.width)), tall })

  // The pictures of the frame on display come first. The rest are there before anybody turns to them.
  useEffect(() => {
    const first = frames.find(({ name }) => name === frame)
    return shelf.want(picturesIn(round, [first, ...frames.filter(one => one !== first)]))
  }, [shelf, round.ask, frame])

  const card = front.kind === 'known' ? front.value.cards[round.design] : undefined
  return html`
    <${DesignStage} shelf=${shelf} round=${round} frame=${frame} tall=${tall} stand=${stand}>
      <h1>${round.question}</h1>
      ${card !== undefined && card.brief !== '' && html`<p>${card.brief}</p>`}
    <//>
    <footer className="db-beam">
      <div className="db-bar">
        <a className="db-sign db-back" href=${`#${designBoardPath(installationId)}`} aria-label="볼 것으로 돌아가기" title="볼 것">
          <svg viewBox="0 0 24 24" aria-hidden="true"><path d="m15 5-7 7 7 7" /></svg>
        </a>
        ${!single && html`<${DesignThumbs} shelf=${shelf} round=${round} frame=${frame} stand=${stand} />`}
        <${DesignFrames} frames=${frames} frame=${frame} onFrame=${setFrame} />
        <${DesignAlone} stand=${stand} />
      </div>
    </footer>`
}

export function DesignChoose({ board, design, round: number }: { board: Board; design: string; round: number }) {
  const { store } = board
  useEffect(() => store.watchFront(), [store])
  useEffect(() => store.watchDesign(design), [store, design])
  const round = roundOf(store, design, number)
  if (round !== undefined) return html`<${Question} key=${round.ask} board=${board} round=${round} />`
  const history = store.design(design).value
  const trouble = history.kind === 'failed' ? history.say : history.kind === 'known' ? history.trouble : undefined
  const say = trouble ?? (history.kind === 'known' && history.whole ? '그런 물음이 없습니다.' : null)
  return html`
    <div className="db-alone">
      ${say === null
        ? html`<p role="status">물음을 읽고 있습니다.</p>`
        : html`
          <p role="alert">${say}</p>
          ${trouble !== undefined && html`<button type="button" className="db-key" onClick=${board.refresh}>다시 읽기</button>`}
          <a className="db-key" href=${`#${designBoardPath(board.installationId)}`}>볼 것</a>`}
    </div>`
}
