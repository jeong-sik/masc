/** One question: the drafts, and what the person answers. Nothing is decided before 「맡기기」. */

import { useEffect, useLayoutEffect, useState } from 'react'
import { html } from '../../lib/html'
import { designBoardPath, designDraftLink, designQuestionLink, designStoryLink } from '../../routes/paths'
import { isMobileViewport } from '../../shell/shell-state'
import { addonAskKey } from '../runtime/addon-asks-read'
import type { Facet, Round } from './design-answers'
import { askOnBoard } from './design-ask'
import type { Board } from './design-board'
import { nameOf } from './design-frames'
import { DesignHand, DesignSaid, saidIn, type Said } from './design-hand'
import { DesignAlone, DesignFrames, DesignHelpToggle, DesignPinToggle, DesignThumbs, DesignZoom } from './design-look'
import { forgetMarks, mark, marksOn, sayingOf, saysSomething, type Which } from './design-marks'
import { DesignWord } from './design-pinning'
import { useSheets } from './design-sheets'
import { DesignStage } from './design-stage'
import { roundOf, troubleIn } from './design-store'

/**
 * With more letters than this a question is drawn smaller. At its full size it would take a third line of a window that is
 * 1440px wide, and push the drafts out of its foot.
 */
const FULL_SIZE_LETTERS = 60

const same = (one: Which | null, other: Which) =>
  one?.kind === other.kind && (other.kind !== 'this' || (one.kind === 'this' && one.draft === other.draft))

function Question({ board, round }: { board: Board; round: Round }) {
  const { installationId, marksScope, shelf, counter } = board
  const front = board.store.front.value
  const single = round.order.length === 1

  const marks = marksOn(marksScope, round)
  const handIn = counter.of(round).value
  const said: Said | null = round.answer !== null ? saidIn(round.answer) : handIn.kind === 'recorded' ? handIn.marks : null
  const open = said === null && round.withdrawn === null
  const { which } = said ?? marks
  const chosen = which?.kind === 'this' ? round.order.indexOf(which.draft) : null

  const { sheets, frames, frame, setFrame, tall, stand, pinning } = useSheets(
    board, round, chosen, (_, index) => ({ name: nameOf(index), number: index + 1 }),
  )
  const pointing = pinning.pointed !== null
  const [hand, setHand] = useState<'folded' | 'open' | 'writes'>(() => (saysSomething(marks) ? 'open' : 'folded'))
  const answering = open && !pointing && hand !== 'folded'
  // On a telephone the buttons to look with take a line of their own. They rest there while the panel for an answer is
  // open, as they do in design-draft.ts while a change is asked for. Two fingers still bring a draft nearer.
  const resting = answering && isMobileViewport.value

  // The strip above the page leaves this question out. It does so before the first paint, or the drafts would jump.
  useLayoutEffect(() => {
    const here = addonAskKey({ declaration_id: installationId, ask_id: round.ask })
    askOnBoard.value = here
    return () => { if (askOnBoard.peek() === here) askOnBoard.value = null }
  }, [installationId, round.ask])
  // An answer is shown with the draft that it chose, whoever gave it.
  useEffect(() => { if (!open && chosen !== null) stand.bring(chosen) }, [open, chosen])
  // What is marked on a closed question can become nothing any more. It goes when the person does.
  useEffect(() => (open ? undefined : () => forgetMarks(marksScope, round)), [marksScope, round.ask, open])

  const answer = (next: Which) => {
    const taken = same(marks.which, next)
    mark(marksScope, round, { which: taken ? null : next })
    if (!taken) setHand('open')
  }
  const unfold = () => setHand(hand !== 'folded' ? 'folded' : saysSomething(marks) ? 'open' : 'writes')
  const locked = handIn.kind === 'sending' || handIn.kind === 'closed'
  const foot = (index: number) => {
    const held = chosen === index
    const words = sayingOf('this', round)
    return html`
      ${held && html`<i className="db-band" aria-hidden="true" />`}
      ${open
        ? html`
          <button
            type="button" className="db-clip" aria-pressed=${held} aria-label=${single ? words : `${nameOf(index)}, ${words}`}
            disabled=${locked} onClick=${() => answer({ kind: 'this', draft: round.order[index]! })}
          >${!single && html`<small>${nameOf(index)}</small>`}${words}</button>`
        : held && html`<span className="db-clip" data-shut="true">${!single && html`<small>${nameOf(index)}</small>`}${words}</span>`}`
  }
  const all = (kind: 'alike' | 'none') => html`
    <button
      type="button" className="db-key db-soft" aria-pressed=${which?.kind === kind} disabled=${locked}
      onClick=${() => answer({ kind })}
    >${sayingOf(kind, round)}</button>`

  const card = front.kind === 'known' ? front.value.cards[round.design] : undefined
  const next = front.kind === 'known' ? front.value.waiting.find(one => one.ask !== round.ask && counter.waits(one)) : undefined
  return html`
    <${DesignStage} shelf=${shelf} sheets=${sheets} tall=${tall} stand=${stand} pinning=${pinning} foot=${foot}>
      ${round.decides !== null && html`<p className="db-decides">${round.decides.say}</p>`}
      <h1 data-long=${round.question.length > FULL_SIZE_LETTERS || undefined}>${round.question}</h1>
      ${round.because !== null && html`<p className="db-because">${round.because}</p>`}
      <p>${card?.brief} <a href=${`#${designStoryLink(installationId, round.design)}`}>${round.design} 내력</a></p>
    <//>
    <footer className="db-beam">
      <${DesignWord} pinning=${pinning} />
      ${answering && html`
        <${DesignHand}
          round=${round} marks=${marks} handIn=${handIn} locked=${locked} writes=${hand === 'writes'}
          onMark=${(change: { because?: readonly Facet[]; words?: string }) => mark(marksScope, round, change)}
          recipient=${counter.recipient(round)}
          onHandIn=${() => void counter.handIn(round)}
        />`}
      ${!pointing && !open && html`
        <${DesignSaid} round=${round} said=${said} told=${handIn.kind === 'recorded' ? handIn.told : null} left=${marks.words.trim()}>
          ${said?.which?.kind === 'this' && html`
            <a className="db-key" href=${`#${designDraftLink(installationId, round.design, said.which.draft)}`}>고른 시안 열기</a>`}
          ${next !== undefined && html`<a className="db-key" href=${`#${designQuestionLink(installationId, next)}`}>다음 물음</a>`}
          <a className="db-key db-soft" href=${`#${designBoardPath(installationId)}`}>볼 것</a>
        <//>`}
      <div className="db-bar">
        <a className="db-sign db-back" href=${`#${designBoardPath(installationId)}`} aria-label="볼 것으로 돌아가기" title="볼 것">
          <svg viewBox="0 0 24 24" aria-hidden="true"><path d="m15 5-7 7 7 7" /></svg>
        </a>
        ${!single && html`<${DesignThumbs}
          shelf=${shelf} sheets=${sheets} stand=${stand} chosen=${chosen}
          tied=${which?.kind === 'alike' || which?.kind === 'none' ? which.kind : undefined}
        />`}
        <${DesignFrames} frames=${frames} frame=${frame} onFrame=${setFrame} />
        ${!resting && html`
          <${DesignAlone} stand=${stand} />
          <${DesignZoom} stand=${stand} />
          <${DesignPinToggle} stand=${stand} />
          <${DesignHelpToggle} stand=${stand} />`}
        ${open && html`
          <div className="db-others" role="group" aria-label="다른 답">
            ${!single && all('alike')}
            ${all('none')}
            <button type="button" className="db-key db-soft" aria-expanded=${hand !== 'folded'} onClick=${unfold}>
              ${hand !== 'folded' ? '접기' : saysSomething(marks) ? '맡기러 가기' : '말로 하기'}
            </button>
          </div>`}
      </div>
    </footer>`
}

export function DesignChoose({ board, design, round: number }: { board: Board; design: string; round: number }) {
  const { store, counter } = board
  useEffect(() => store.watchFront(), [store])
  useEffect(() => store.watchDesign(design), [store, design])
  useEffect(() => { counter.prepare() }, [counter])
  const round = roundOf(store, design, number)
  if (round !== undefined) return html`<${Question} key=${round.ask} board=${board} round=${round} />`
  const history = store.design(design).value
  const trouble = troubleIn(history)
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
