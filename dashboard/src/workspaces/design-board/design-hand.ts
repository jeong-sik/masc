/** What the person says about the drafts: why, in words, and 「맡기기」. After that, the answer that stands. */

import { useEffect, useId, useRef, type ReactNode } from 'react'
import './design-hand.css'
import { html } from '../../lib/html'
import { formatRelativeTime } from '../../lib/format-time'
import type { ToldKeeper } from '../runtime/addon-asks-read'
import type { Answer, Facet, Round } from './design-answers'
import { nameOf } from './design-frames'
import type { HandIn } from './design-hand-in'
import { saysSomething, type Marks, type Which } from './design-marks'

const FACET_NAMES: Readonly<Record<Facet, string>> = {
  colour: '색', type: '글자', scale: '크기', space: '여백', shape: '모양', motion: '움직임',
}

/** What became of the last try, when there is still something to do about it. */
function sayOf(handIn: HandIn): string | null {
  switch (handIn.kind) {
    case 'idle':
    case 'sending':
    case 'recorded': return null
    case 'closed': return '이미 닫힌 물음입니다. 답을 읽고 있습니다.'
    case 'unsure': return '답이 갔는지 확인하지 못했습니다. 다시 맡겨도 한 번만 적힙니다.'
    case 'refused': return handIn.say
  }
}

/** The facets in which the drafts differ are straps: a pressed one is pulled tight and buckled. */
export function DesignHand({ round, marks, handIn, locked, writes, recipient, onMark, onHandIn }: {
  round: Round
  marks: Marks
  handIn: HandIn
  /** An answer is on its way, or none is taken any more. */
  locked: boolean
  /** The person came here to write. */
  writes: boolean
  /** Who hears of the answer. */
  recipient: string
  onMark: (change: Partial<Marks>) => void
  onHandIn: () => void
}) {
  const words = useRef<HTMLTextAreaElement>(null)
  const hears = useId()
  useEffect(() => { if (writes) words.current?.focus() }, [writes])
  const turn = (facet: Facet) => onMark({
    because: marks.because.includes(facet) ? marks.because.filter(one => one !== facet) : [...marks.because, facet],
  })
  return html`
    <div className="db-hand">
      ${round.differ.length > 0 && round.order.length > 1 && html`
        <div className="db-why" role="group" aria-label="무엇 때문인가요?">
          <p aria-hidden="true">무엇 때문인가요?</p>
          <div className="db-straps">
            ${round.differ.map(facet => html`
              <button
                key=${facet} type="button" className="db-strap" data-facet=${facet} aria-label=${FACET_NAMES[facet]}
                aria-pressed=${marks.because.includes(facet)} disabled=${locked} onClick=${() => turn(facet)}
              ><span>${FACET_NAMES[facet]}</span></button>`)}
          </div>
        </div>`}
      <div className="db-say">
        <textarea
          ref=${words} className="db-words" rows="1" aria-label="하고 싶은 말" placeholder="하고 싶은 말"
          value=${marks.words} disabled=${locked}
          onInput=${(event: { currentTarget: HTMLTextAreaElement }) => onMark({ words: event.currentTarget.value })}
        ></textarea>
        <button
          type="button" className="db-key db-hand-in" disabled=${!saysSomething(marks)} aria-disabled=${locked} onClick=${onHandIn}
          aria-describedby=${hears}
        >${handIn.kind === 'sending' ? '맡기는 중' : '맡기기'}</button>
      </div>
      <p id=${hears} className="db-quiet db-hears">${recipient}</p>
      <p className="db-note" role="status">${sayOf(handIn)}</p>
    </div>`
}

/** An answer as the screen shows it: what was just handed in, or what the studio keeps, with who gave it and when. */
export interface Said extends Marks { readonly by?: Pick<Answer, 'who' | 'at'> }

export function saidIn(answer: Answer): Said {
  const { because, words } = answer
  switch (answer.answer) {
    case 'this': return { which: { kind: 'this', draft: answer.draft }, because, words, by: answer }
    case 'alike':
    case 'none': return { which: { kind: answer.answer }, because, words, by: answer }
    case 'words': return { which: null, because, words, by: answer }
  }
}

function verdictOf({ order }: Round, which: Which): string {
  const single = order.length === 1
  switch (which.kind) {
    case 'this': return single ? '이대로 좋습니다' : `${nameOf(order.indexOf(which.draft))}, 이것`
    case 'alike': return '비슷합니다'
    case 'none': return single ? '다시 그려 주세요' : '다 별로입니다'
  }
}

function toldLine(told: ToldKeeper | null): ReactNode {
  if (told === null) return null
  return told.delivered
    ? html`<p className="db-quiet">${told.keeper}에게 전했습니다.</p>`
    : html`<p className="db-note">답은 적혔지만 ${told.keeper}에게 전하지 못했습니다. ${told.detail}</p>`
}

function Answered({ round, said: { which, because, words, by }, told }: { round: Round; said: Said; told: ToldKeeper | null }) {
  return html`
    ${which !== null && html`<p className="db-verdict">${verdictOf(round, which)}</p>`}
    ${because.length > 0 && html`
      <ul className="db-straps" aria-label="까닭">
        ${because.map(facet => html`
          <li key=${facet} className="db-strap" data-facet=${facet} data-tight="true"><span>${FACET_NAMES[facet]}</span></li>`)}
      </ul>`}
    ${words.trim() !== '' && html`<p className="db-quote">${words.trim()}</p>`}
    ${by !== undefined && html`<p className="db-quiet">${by.who} · ${formatRelativeTime(by.at)}</p>`}
    ${toldLine(told)}`
}

/** A question that takes no answer any more: `said` is the one that it has, `null` when it was taken back. */
export function DesignSaid({ round, said, told, left, children }: {
  round: Round; said: Said | null; told: ToldKeeper | null
  /** The words that are still marked here. When the answer does not have them, somebody else was first. */
  left: string
  /** Where to go from here. */
  children: ReactNode
}) {
  const answer = useRef<HTMLDivElement>(null)
  // The button that handed it in is gone, and the focus with it.
  useEffect(() => { if (document.activeElement === document.body) answer.current?.focus({ preventScroll: true }) }, [])
  return html`
    <div ref=${answer} className="db-hand db-said" role="group" aria-label="답" tabIndex=${-1}>
      ${said !== null
        ? html`<${Answered} round=${round} said=${said} told=${told} />`
        : html`<p className="db-verdict">거둔 물음입니다</p><p className="db-quote">${round.withdrawn}</p>`}
      ${left !== '' && left !== said?.words.trim() && html`<p className="db-quote db-left"><small>맡기지 않은 말</small>${left}</p>`}
      <div className="db-next">${children}</div>
    </div>`
}
