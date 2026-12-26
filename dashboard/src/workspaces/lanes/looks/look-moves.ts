/** The question of a move, and what came of one, beside the thing they are about. */

import { useEffect, useRef, useState, type MouseEvent as ReactMouseEvent, type RefObject } from 'react'
import { html } from '../../../lib/html'
import type { MoveQuestion, MoveWords } from './lane-moves'
import type { Box, Thing } from '../../../flow-views/look'
import { placeByCard, placeOf, useEachFrame, useHang, type Corner, type Point } from './look-hang'
import './look-moves.css'

type Options = MoveQuestion['options']

/** More options than this stand in two columns. */
const ONE_COLUMN = 6

/** The options as they come, those of one sender under its name. */
function bySender(options: Options): readonly { readonly sender: string | null; readonly options: Options }[] {
  const senders = new Set(options.map(({ group }) => group ?? null))
  return [...senders].map((sender) => ({ sender, options: options.filter(({ group }) => (group ?? null) === sender) }))
}

export function MoveQuestionCard({ question }: { readonly question: MoveQuestion }) {
  const { confirm } = question
  const [ticks, setTicks] = useState<{ readonly question: MoveQuestion; readonly ids: readonly string[] }>({ question, ids: [] })
  if (ticks.question !== question) setTicks({ question, ids: [] })
  const toggle = (id: string) => setTicks(({ ids }) => ({
    question, ids: ids.includes(id) ? ids.filter((other) => other !== id) : [...ids, id],
  }))
  const [first] = question.options
  // What every option says is said once, above them.
  const shared = first !== undefined && question.options.length > 1 && question.options.every(({ detail }) => detail === first.detail) ? first.detail : null
  return html`
    <div>
      <h2>${question.text}</h2>
      ${shared !== null && html`<p className="lk-soft">${shared}</p>`}
    </div>
    <div className="lk-senders" data-many=${question.options.length > ONE_COLUMN || undefined}>
      ${bySender(question.options).map(({ sender, options }) => html`
        <section key=${sender ?? ''}>
          ${sender !== null && html`<h3>${sender}</h3>`}
          <ul className="lk-options">
            ${options.map(({ id, label, detail }) => html`
              <li key=${id}>
                <button
                  type="button"
                  role=${confirm === null ? undefined : 'checkbox'}
                  aria-checked=${confirm === null ? undefined : ticks.ids.includes(id)}
                  onClick=${() => { if (confirm === null) question.answer([id]); else toggle(id) }}
                >
                  <span>${label}</span>
                  ${detail !== null && shared === null && html`<small>${detail}</small>`}
                </button>
              </li>
            `)}
          </ul>
        </section>
      `)}
    </div>
    <footer className="lk-foot">
      ${confirm !== null && html`
        <button type="button" className="lk-press" disabled=${ticks.ids.length === 0} onClick=${() => question.answer(ticks.ids)}>${confirm}</button>
      `}
      <button type="button" className="lk-quiet" onClick=${question.cancel}>취소</button>
    </footer>
  `
}

/** Long enough to read the words, and to reach for the way back when there is one. */
const WORDS_LAST_MS = 6_000
const UNDO_LASTS_MS = 12_000

/** They go away by themselves, but not from under a hand or a key that is on any of them. */
function Words({ words, named, held, onOver, onUndo }: {
  readonly words: MoveWords
  /** False beside the card of the flow, which says its name. */
  readonly named: boolean
  readonly held: boolean
  readonly onOver: (id: number) => void
  readonly onUndo: (event: ReactMouseEvent<HTMLElement>) => void
}) {
  const { id } = words
  // The time was given with the way back, and stays when that is withdrawn.
  const [lasts] = useState(words.undo === null ? WORDS_LAST_MS : UNDO_LASTS_MS)
  useEffect(() => {
    if (held) return undefined
    const timer = setTimeout(() => onOver(id), lasts)
    return () => clearTimeout(timer)
  }, [id, held, lasts, onOver])
  return html`
    <div className="lk-words" data-tone=${words.tone} title=${words.why ?? undefined}>
      <p>${named && words.flow !== null && html`<b>${words.flow.name}</b>`}<span>${words.text}</span></p>
      ${words.undo !== null && html`<button type="button" className="lk-press" onClick=${(event: ReactMouseEvent<HTMLElement>) => { onUndo(event); words.undo?.() }}>되돌리기</button>`}
    </div>
  `
}

/** They stand by the open card, or beside the thing the newest of them are about. */
export function HungWords({ words, opened, stage, card, cardCorner, boxOf, hand, onOver }: {
  readonly words: readonly [MoveWords, ...MoveWords[]]
  /** The flow whose card is open. */
  readonly opened: string | null
  readonly stage: RefObject<HTMLElement | null>
  readonly card: RefObject<HTMLElement | null>
  readonly cardCorner: RefObject<Corner | null>
  readonly boxOf: (thing: Thing) => Box | null
  readonly hand: Point | null
  readonly onOver: (id: number) => void
}) {
  const hung = useRef<HTMLDivElement>(null)
  const corner = useRef<Corner | null>(null)
  const byCard = useRef(false)
  const [held, setHeld] = useState(false)
  const newest = words.at(-1) ?? words[0]
  const placed = useRef(newest.id)
  if (newest.id > placed.current) {
    placed.current = newest.id
    corner.current = null
  }
  useEachFrame(() => {
    if (hung.current === null || stage.current === null) return
    if (card.current === null || cardCorner.current === null) {
      // The place by the card means nothing without it.
      if (byCard.current) corner.current = null
      byCard.current = false
      return
    }
    const room = { width: stage.current.clientWidth, height: stage.current.clientHeight }
    const cardSize = { width: card.current.offsetWidth, height: card.current.offsetHeight }
    const size = { width: hung.current.offsetWidth, height: hung.current.offsetHeight }
    const at = placeByCard({ ...placeOf(cardCorner.current, cardSize, room), ...cardSize }, cardCorner.current.up, size, room)
    corner.current = { ...at, toLeft: false, up: false }
    byCard.current = true
  })
  // A Keeper may have no place in the look. Its flow has one.
  const place = () => boxOf(newest.at) ?? (newest.flow === null ? null : boxOf({ kind: 'flow', id: newest.flow.id }))
  useHang(hung, stage, () => (card.current === null ? place() : null), hand, corner)
  const onUndo = (event: ReactMouseEvent<HTMLElement>) => {
    // The button goes with its words. What has the keyboard stays in the card, or goes back to the walk.
    const frame = event.currentTarget.closest<HTMLElement>('.lk-frame')
    const walk = event.detail === 0 ? frame?.querySelector<HTMLElement>('.lk-walk') : null
    const next = card.current ?? walk ?? frame
    next?.focus({ preventScroll: true })
    setHeld(false)
  }
  return html`
    <div
      ref=${hung}
      className="lk-hung"
      onPointerEnter=${() => setHeld(true)}
      onPointerLeave=${() => setHeld(false)}
      onFocus=${() => setHeld(true)}
      onBlur=${() => setHeld(false)}
    >
      ${words.map((one) => html`
        <${Words} key=${one.id} words=${one} named=${one.flow?.id !== opened} held=${held} onOver=${onOver} onUndo=${onUndo} />
      `)}
    </div>
  `
}
