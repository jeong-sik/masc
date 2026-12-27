/** What the person says about the drafts: why, in words, and 「맡기기」. After that, the answer that stands. */

import { useEffect, useId, useRef, type ReactNode } from 'react'
import './design-hand.css'
import { authSession } from '../../core/auth'
import { html } from '../../lib/html'
import { formatRelativeTime } from '../../lib/format-time'
import { shortIdentifier } from '../../lib/short-id'
import type { ToldKeeper } from '../../api/addon-asks'
import type { Answer, Aspect, Facet, Round } from './design-answers'
import { nameOf } from './design-frames'
import type { HandIn } from './design-hand-in'
import { sayingOf, saysSomething, type Marks, type Which } from './design-marks'

export const FACET_NAMES: Readonly<Record<Facet, string>> = {
  colour: '색', type: '글자체', scale: '글자 크기', space: '여백', shape: '모양', motion: '움직임',
}
const ASPECT_NAMES: Readonly<Record<Aspect, string>> = { ...FACET_NAMES, build: '배치', content: '내용' }

const amongSeveral = ({ order }: Round) => order.length > 1
const aboutTheLook = ({ decides }: Round) => decides?.what === 'look'

/**
 * What a no often means: the few words on the button, the sentence that a touch writes, and when it is offered. The long
 * one is second, where the edge of a phone cuts it off and so shows that there are more.
 */
const READY: readonly { readonly says: string; readonly writes: string; readonly when?: (round: Round) => boolean }[] = [
  { says: '우리 것과 안 맞습니다', writes: '우리 것과 안 맞습니다. 지금 쓰는 것부터 봐 주세요.' },
  { says: '무엇을 고르는지 모르겠습니다', writes: '무엇을 고르는지 모르겠습니다. 한 가지만 다르게 보여 주세요.', when: amongSeveral },
  { says: '어디서 본 듯합니다', writes: '어디서 본 듯합니다. 새로 그려 주세요.' },
  { says: '더 과감하게', writes: '더 과감하게 해 주세요.', when: aboutTheLook },
  { says: '더 차분하게', writes: '더 차분하게 해 주세요.', when: aboutTheLook },
]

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

/** Each is a line of the person's own words from then on. A second touch takes the line out, as long as it is unchanged. */
function ReadySentences({ round, words, locked, onWords }: {
  round: Round; words: string; locked: boolean; onWords: (words: string) => void
}) {
  const lines = words.split('\n')
  const turn = (sentence: string) => {
    if (lines.includes(sentence)) onWords(lines.filter(line => line !== sentence).join('\n'))
    else onWords(words.trim() === '' ? sentence : `${words.trimEnd()}\n${sentence}`)
  }
  return html`
    <div className="db-ready-lines" role="group" aria-label="자주 하는 말">
      ${READY.filter(({ when }) => when?.(round) ?? true).map(({ says, writes }) => html`
        <button
          key=${says} type="button" className="db-key db-soft" aria-pressed=${lines.includes(writes)} disabled=${locked}
          onClick=${() => turn(writes)}
        >${says}</button>`)}
    </div>`
}

/** What the drafts differ in are straps: a pressed one is pulled tight and buckled. */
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
  const turn = (aspect: Aspect) => onMark({
    because: marks.because.includes(aspect) ? marks.because.filter(one => one !== aspect) : [...marks.because, aspect],
  })
  const none = marks.which?.kind === 'none'
  return html`
    <div className="db-hand">
      ${none && html`
        <${ReadySentences}
          round=${round} words=${marks.words} locked=${locked} onWords=${(written: string) => onMark({ words: written })}
        />`}
      ${round.differ.length > 0 && round.order.length > 1 && html`
        <div className="db-why" role="group" aria-label="무엇 때문인가요?">
          <p aria-hidden="true">무엇 때문인가요?</p>
          <div className="db-straps">
            ${round.differ.map(aspect => html`
              <button
                key=${aspect} type="button" className="db-strap" data-aspect=${aspect} aria-label=${ASPECT_NAMES[aspect]}
                aria-pressed=${marks.because.includes(aspect)} disabled=${locked} onClick=${() => turn(aspect)}
              ><span>${ASPECT_NAMES[aspect]}</span></button>`)}
          </div>
        </div>`}
      <div className="db-say">
        <textarea
          ref=${words} className="db-words" rows="1" aria-label="하고 싶은 말"
          placeholder=${none ? '빠진 것이 있으면 적어 주세요' : '하고 싶은 말'} value=${marks.words} disabled=${locked}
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

function verdictOf(round: Round, which: Which): string {
  const saying = sayingOf(which.kind, round)
  return which.kind === 'this' && round.order.length > 1 ? `${nameOf(round.order.indexOf(which.draft))}, ${saying}` : saying
}

function toldLine(told: ToldKeeper | null): ReactNode {
  if (told === null) return null
  return told.delivered
    ? html`<p className="db-quiet">${told.keeper}에게 전했습니다.</p>`
    : html`<p className="db-note">답은 적혔지만 ${told.keeper}에게 전하지 못했습니다. ${told.detail}</p>`
}

/** masc keeps the account of whoever answered, and no name. Their own answer is 「나」 to a person, and others can be told apart. */
export function personOf(who: string | null): string {
  if (who === null) return '누군가'
  const session = authSession.value
  return session.kind === 'signed_in' && session.accountId === who ? '나' : `사용자 ${shortIdentifier(who)}`
}

/** The reasons and the words of an answer, and who gave it. */
export function Reasons({ said: { because, words, by } }: { said: Said }) {
  return html`
    ${because.length > 0 && html`
      <ul className="db-straps" aria-label="까닭">
        ${because.map(aspect => html`
          <li key=${aspect} className="db-strap" data-aspect=${aspect} data-tight="true"><span>${ASPECT_NAMES[aspect]}</span></li>`)}
      </ul>`}
    ${words.trim() !== '' && html`<p className="db-quote">${words.trim()}</p>`}
    ${by !== undefined && html`<p className="db-quiet">${personOf(by.who)} · ${formatRelativeTime(by.at)}</p>`}`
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
        ? html`
          ${said.which !== null && html`<p className="db-verdict">${verdictOf(round, said.which)}</p>`}
          <${Reasons} said=${said} />
          ${toldLine(told)}`
        : html`<p className="db-verdict">거둔 물음입니다</p><p className="db-quote">${round.withdrawn}</p>`}
      ${left !== '' && left !== said?.words.trim() && html`<p className="db-quote db-left"><small>맡기지 않은 말</small>${left}</p>`}
      <div className="db-next">${children}</div>
    </div>`
}
