/** 「볼 것」: the questions that wait for a person. */

import { useEffect } from 'react'
import { formatRelativeTime } from '../../lib/format-time'
import { html } from '../../lib/html'
import { entityPath, ROUTE } from '../../routes/paths'
import type { Card, Round } from './design-answers'
import type { Board } from './design-board'

function Bundle({ round, card }: { round: Round; card: Card | undefined }) {
  return html`
    <article className="db-bundle">
      <strong>${round.question}</strong>
      <span className="db-quiet">
        ${card !== undefined && card.brief !== '' && html`<span>${card.brief}</span>`}
        <span>${round.who} · ${formatRelativeTime(round.at)}</span>
      </span>
    </article>`
}

export function DesignWaiting({ board }: { board: Board }) {
  const { installationId, store } = board
  const front = store.front.value
  const trouble = front.kind === 'failed' ? front.say : front.kind === 'known' ? front.trouble : undefined
  const known = front.kind === 'known' ? front.value : undefined
  const waiting = known?.waiting ?? []

  useEffect(() => store.watchFront(), [store])

  return html`
    <div className="db-table">
      <header className="db-title">
        <a className="db-sign db-out" href=${`#${entityPath(ROUTE.lanesAddons, installationId)}`} aria-label="플러그인 보기" title="플러그인 보기">
          <svg viewBox="0 0 24 24" aria-hidden="true"><path d="m15 5-7 7 7 7" /></svg>
        </a>
        <h1>볼 것</h1>
      </header>
      ${trouble !== undefined && html`
        <p role="alert">${trouble}</p>
        <button type="button" className="db-key" onClick=${store.refresh}>다시 읽기</button>`}
      ${front.kind === 'unread' && html`<p role="status">물음을 읽고 있습니다.</p>`}
      ${front.kind === 'known' && front.whole && waiting.length === 0 && html`<p role="status">기다리는 물음이 없습니다.</p>`}
      <div className="db-bundles">
        ${waiting.map(round => html`<${Bundle} key=${round.ask} round=${round} card=${known?.cards[round.design]} />`)}
      </div>
    </div>`
}
