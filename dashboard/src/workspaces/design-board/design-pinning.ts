/** Leaving a word at a place of a picture: the pins in the page, and what the beam offers for the place pointed at. */

import { computed, type ReadonlySignal } from '@preact/signals-react'
import { useCallback, useEffect, useMemo, useRef, useState, type KeyboardEvent, type PointerEvent } from 'react'
import './design-pinning.css'
import { formatRelativeTime } from '../../lib/format-time'
import { html } from '../../lib/html'
import { isDismissEscape, isUnmodifiedKeyDown } from '../../lib/keyboard'
import type { Shot, Word } from './design-answers'
import { arrange, ArrangeOptions, ArrangeToggle, carriedBy, MoveHandle, shiftOf, type Arrangement, type Carried } from './design-arrange'
import type { Board } from './design-board'
import type { Point } from './design-elements'
import { shotOf, type Lot } from './design-frames'
import { ElementProperties, useInspection, type Inspection } from './design-inspect'
import { hearerOf, useStanding } from './design-mail'
import { PinInHand, revealAfterLayout, type Reveal } from './design-pin-handle'
import { saidBy, type Left } from './design-pins'
import { conversation } from './design-request'
import type { Stand } from './design-stand'
import { guardSecondTap, type Tap } from './design-touch'

/** The words that lie ready, each with the glass of its pin's head. */
const READY = [
  { say: '더 크게', glass: 'topaz' },
  { say: '더 작게', glass: 'sapphire' },
  { say: '답답합니다', glass: 'amethyst' },
  { say: '빼 주세요', glass: 'onyx' },
  { say: '이대로 두세요', glass: 'emerald' },
] as const
export const glassOf = (say: string) => READY.find(ready => ready.say === say)?.glass

type Place = Omit<Word, 'say'> & Pick<Shot, 'picture'>

/** What the person points at. */
export type Pointed =
  | {
      readonly kind: 'place'
      readonly place: Place
      /** Another number for each pin that goes in, and the same one while that is moved. */
      readonly pin: number
      readonly tap?: Tap
      readonly carried?: Carried
      /** A first drag can end before we know what was picked. */
      readonly pending?: Point
    }
  | { readonly kind: 'word'; readonly word: Left }

export interface Pinning {
  readonly board: Board
  readonly design: string
  readonly words: readonly Left[]
  readonly pointed: Pointed | null
  readonly details: ReadonlySignal<{ inspection: Inspection; arrangement: Arrangement | null }>
  /** Whether what the person points at is on this picture of a draft. */
  isOn(draft: number, shot: Shot): boolean
  point(at: Pointed | null): void
  /** Sticks a new pin in. A gesture can carry the element away from the place that was pressed. */
  put(place: Place, gesture?: { by?: Point; tap?: Tap }): void
  readonly reveal: Reveal
  /** Leaves this word where the person points, about the element that they chose there. */
  leave(say: string): void
  takeBack(word: Left): Promise<string | null>
  /** Sends once more what did not get there. */
  send(): void
}

export function usePinning(board: Board, lot: Lot, frame: string, stage: Stand['stage']): Pinning {
  const { pins, mail } = board
  const { design } = lot
  const [at, setAt] = useState<Pointed | null>(null)
  const pin = useRef(0)
  // Whether opened by a button, a key or a drag, the editor can resize
  // the stage. Read its scroll position before that change invalidates layout.
  const before = useRef<Point | undefined>(undefined)
  const remember = useCallback(() => {
    if ((globalThis as typeof globalThis & {deferBefore?:boolean}).deferBefore) return
    const view = stage.current
    before.current = view ? { x: view.scrollLeft, y: view.scrollTop } : undefined
  }, [stage])
  const point = useCallback((next: Pointed | null) => {
    if (next?.kind === 'place') remember()
    else before.current = undefined
    setAt(next)
  }, [remember])
  const reveal = useCallback((target: HTMLElement | null) => {
    const from = before.current
    before.current = undefined
    return revealAfterLayout(target, from)
  }, [])
  useEffect(() => { void pins.send(design) }, [pins, design])
  const left = pins.of(design)
  const words = lot.unanswered ? left.filter(({ by }) => by === undefined) : left
  // A word is shown as it is now, and no more when it is gone.
  const word = at?.kind === 'word' ? words.find(({ key }) => key === at.word.key) : undefined
  const pointed = at?.kind !== 'word' ? at : word === undefined ? null : { kind: 'word' as const, word }
  const position = pointed?.kind === 'place' ? pointed.place : pointed?.word
  const shot = position?.frame === frame ? shotOf(lot, position.draft, frame) : undefined
  const reading = useInspection(board, design, position, shot?.picture)
  useEffect(() => {
    if (at?.kind !== 'place' || !at.pending || !shot) return
    const { pending } = at
    // Only this still-open pin may take up the delayed movement. A new
    // press, a moved pin, a new drawing or Escape supersedes it.
    return reading.subscribe(result => {
      if (result?.kind === 'reading') return
      const item = result?.kind === 'found' ? result.item : undefined
      const by = item && shiftOf(item, shot, pending)
      const carried = item && by && (by.x || by.y) ? carriedBy(item.mark, by) : undefined
      setAt(current => current === at ? { ...at, pending: undefined, carried } : current)
    })
  }, [at, reading, shot])
  // A worker reply or a change of ancestor concerns only the selected
  // sheet and the editor. They share one proposal for this element.
  const editable = pointed?.kind === 'place'
  const carried = pointed?.kind === 'place' ? pointed.carried : undefined
  const details = useMemo(() => computed(() => {
    const inspection = reading.value
    const arrangement = editable && inspection?.kind === 'found' ? arrange(inspection, remember, carried) : null
    return { inspection, arrangement }
  }), [reading, editable, carried, remember])

  const pointing = pointed !== null
  useEffect(() => {
    if (!pointing) return
    const close = (event: globalThis.KeyboardEvent) => {
      if (!isDismissEscape(event)) return
      event.preventDefault()
      event.stopPropagation()
      point(null)
    }
    window.addEventListener('keydown', close)
    return () => window.removeEventListener('keydown', close)
  }, [pointing, point])

  return {
    board, design, words, pointed, point, details, reveal,
    isOn: (draft, { frame, picture }) => position?.draft === draft && position.frame === frame && position.picture === picture,
    put(place, gesture) {
      const by = gesture?.by
      const { picked } = place
      const went = picked !== undefined && by !== undefined && (by.x !== 0 || by.y !== 0)
      point({ kind: 'place', place, pin: pin.current += 1, carried: went ? carriedBy(picked, by) : undefined,
        tap: gesture?.tap, pending: picked === undefined ? by : undefined })
    },
    leave(say) {
      const inspection = reading.peek()
      if (at?.kind !== 'place' || inspection?.kind === 'changed') return
      // The one that stands out on the page. At the place itself something smaller can lie.
      const picked = inspection?.kind === 'found' ? inspection.item.mark : undefined
      pins.leave(design, { ...at.place, picked, say })
      point(null)
    },
    async takeBack(word) {
      const trouble = await pins.takeBack(design, word)
      if (trouble === null && word.way.kind === 'kept' && word.by === undefined) void mail.takeBack(design, word.way.pin)
      return trouble
    },
    send: () => { void pins.send(design) },
  }
}

/** From here to the right edge a tag has no room, so it hangs to the left. */
const TAG_ROOM = 168

/** The words at places of one draft in one frame, in the order in which its page is read. */
export const wordsOn = (words: readonly Left[], draft: number, frame: string): readonly Left[] =>
  words.filter(at => at.draft === draft && at.frame === frame).sort((one, other) => one.y - other.y || one.x - other.x)

const turned = ({ x }: Pick<Word, 'x'>, shot: Shot, scale: number) => (shot.width - x) * scale < TAG_ROOM || undefined

/** What a control does for as long as it is held, by a finger, a button of the mouse or a key. */
export const holding = (start: () => void, stop: () => void) => ({
  onPointerDown(event: PointerEvent<HTMLElement>) {
    if (event.button !== 0) return
    event.currentTarget.setPointerCapture(event.pointerId)
    start()
  },
  onLostPointerCapture: stop,
  onKeyDown(event: KeyboardEvent) {
    if (!isUnmodifiedKeyDown(event) || (event.key !== ' ' && event.key !== 'Enter')) return
    event.preventDefault()
    if (!event.repeat) start()
  },
  onKeyUp: stop,
  onBlur: stop,
})

/** What was said of the draft before, at the same places of this one. Held, a word shows that draft there. */
export function EarlierWords({ words, shot, scale, onHold }: {
  words: readonly Left[]; shot: Shot; scale: number; onHold: (key: string | null) => void
}) {
  return html`${words.map(word => html`
    <button
      key=${word.key} type="button" className="db-pin db-was" data-turned=${turned(word, shot, scale)}
      aria-label=${`앞 시안에 ${saidBy(word)}. 누르고 있으면 앞 시안이 보입니다`} title="누르고 있으면 앞 시안이 보입니다"
      style=${{ left: word.x * scale, top: Math.min(word.y, shot.height - 1) * scale }}
      ...${holding(() => onHold(word.key), () => onHold(null))}
    ><span>${word.say}</span></button>`)}`
}

/** The pins in the page of one draft. */
export function DesignPins({ pinning, draft, shot, scale }: { pinning: Pinning; draft: number; shot: Shot; scale: number }) {
  const { board, words, pointed, point } = pinning
  const open = pointed?.kind === 'word' ? pointed.word.key : undefined
  const here = pinning.isOn(draft, shot)
  const details = here ? pinning.details.value : null
  const inspection = details?.inspection
  const arrangement = details?.arrangement
  return html`
    ${wordsOn(words, draft, shot.frame).map(word => html`
      <button
        key=${word.key} type="button" className="db-pin" data-glass=${glassOf(word.say)} data-way=${word.way.kind}
        data-by=${word.by === undefined ? undefined : 'keeper'} data-turned=${turned(word, shot, scale)}
        aria-label=${saidBy(word)} title=${word.by} aria-expanded=${word.key === open}
        style=${{ left: word.x * scale, top: word.y * scale }}
        onClick=${() => point(word.key === open ? null : { kind: 'word', word })}
      ><span>${word.say}</span><i aria-hidden="true" /></button>`)}
    ${pointed?.kind === 'place' && here && (arrangement?.open.value
      ? html`
      <${MoveHandle}
        key=${pointed.pin} shelf=${board.shelf} arrangement=${arrangement} shot=${shot} at=${pointed.place} scale=${scale}
        reveal=${pinning.reveal}
      />`
      : html`
      <${PinInHand}
        key=${pointed.pin} shot=${shot} scale=${scale} at=${pointed.place} measured=${inspection?.kind === 'found'}
        reveal=${pinning.reveal}
        onMove=${({ x, y }: Point) => point({ kind: 'place', place: { ...pointed.place, x, y, picked: undefined }, pin: pointed.pin })}
      />`)}`
}

function Close({ onClose }: { onClose: () => void }) {
  return html`
    <button type="button" className="db-sign" aria-label="그만두기" title="그만두기" onClick=${onClose}>
      <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M6 6l12 12M18 6 6 18" /></svg>
    </button>`
}

function NewWord({ inspection, arrangement, tap, cancelPending, hearer, onSay, onClose }: {
  inspection: Inspection; arrangement: Arrangement | null
  tap?: Tap
  cancelPending?: () => void
  /** The Keeper that gets it at once. */
  hearer: string | null
  onSay: (say: string) => void; onClose: () => void
}) {
  const [own, setOwn] = useState('')
  const note = useRef<HTMLTextAreaElement>(null)
  useEffect(() => {
    const stage = document.querySelector<HTMLElement>('.db-stage')
    return () => {
      const active = document.activeElement
      if (active && active.isConnected && active !== document.body && active !== document.documentElement) return
      const target = stage?.isConnected ? stage : document.querySelector<HTMLElement>('.db-stage')
      target?.focus({ preventScroll: true })
    }
  }, [])
  const change = arrangement && arrangement.open.value
  const changed = inspection?.kind === 'changed'
  const ready = !cancelPending && !changed && (change ? arrangement.ready.value : own.trim() !== '')
  const submit = () => {
    if (ready) onSay([arrangement?.words.peek(), own.trim()].filter(Boolean).join('\n'))
  }
  return html`
    <div className="db-hand db-pin-editor" role="group" aria-label="이 자리에 남길 말" onClickCapture=${guardSecondTap(tap)}>
      ${changed
        ? html`<p className="db-inspect" role="status">그림이 바뀌었습니다. 메모를 남길 위치를 다시 골라 주세요.</p>`
        : cancelPending ? html`
          <div className="db-inspect">
            <span role="status">옮길 요소를 확인하고 있어요. 메모를 먼저 작성할 수 있어요.</span>
            <button type="button" className="db-key db-soft" onClick=${() => {
              cancelPending()
              note.current?.focus({ preventScroll: true })
            }}>이동 취소</button>
          </div>`
        : html`<${ElementProperties} inspection=${inspection} move=${change ? arrangement?.edit : undefined}>
            ${arrangement && html`<${ArrangeToggle} arrangement=${arrangement} />`}
          <//>`}
      ${change ? html`<${ArrangeOptions} arrangement=${arrangement} />`
        : html`<div className="db-ready">
        ${READY.map(({ say, glass }) => html`
          <button key=${say} type="button" disabled=${changed || !!cancelPending} className="db-ready-word" data-glass=${glass}
            onClick=${() => onSay(say)}>
            <i aria-hidden="true" />${say}
          </button>`)}
      </div>`}
      <div className="db-say">
        <textarea
          ref=${note} className="db-words" rows="1" aria-label="직접 쓰기" enterKeyHint="send" value=${own}
          placeholder=${change ? '추가 메모' : hearer === null ? '직접 쓰기' : `${hearer}에게 할 말`}
          onInput=${(event: { currentTarget: HTMLTextAreaElement }) => setOwn(event.currentTarget.value)}
          onKeyDown=${(event: KeyboardEvent) => {
            if (event.key !== 'Enter' || !isUnmodifiedKeyDown(event)) return
            event.preventDefault()
            // Cancelling a pending move can transfer a held key here.
            if (!event.repeat) submit()
          }}
        ></textarea>
        <button type="button" className="db-key" disabled=${!ready} onClick=${submit}>${change ? '제안 남기기' : '남기기'}</button>
        <${Close} onClose=${onClose} />
      </div>
    </div>`
}

function LeftWord({ pinning: { board, design, takeBack: onTakeBack, send: onSend }, word, inspection, onClose }: {
  pinning: Pinning; word: Left; inspection: Inspection; onClose: () => void
}) {
  const { say, by, way } = word
  const standing = useStanding(board, design, way.kind === 'kept' && by === undefined ? way.pin : null)
  const [leaving, setLeaving] = useState(false)
  const [stayed, setStayed] = useState<string | null>(null)
  const words = useRef<HTMLDivElement>(null)
  // The focus comes here, and goes back to the pin — or to a surviving pin / stage when removed.
  useEffect(() => {
    const pin = document.querySelector<HTMLElement>('.db-pin[aria-expanded="true"]')
    const stage = pin?.closest<HTMLElement>('.db-stage') ?? document.querySelector<HTMLElement>('.db-stage')
    const initialPins = Array.from((stage ?? document).querySelectorAll<HTMLElement>('.db-pin:not(.db-was)'))
    const prevIndex = pin ? initialPins.indexOf(pin) : -1
    words.current?.focus({ preventScroll: true })
    return () => {
      if (pin?.isConnected) {
        pin.focus({ preventScroll: true })
        return
      }
      const active = document.activeElement
      if (active && active.isConnected && active !== document.body && active !== document.documentElement) return
      const liveStage = stage?.isConnected ? stage : document.querySelector<HTMLElement>('.db-stage')
      if (!liveStage) return
      const remaining = Array.from(liveStage.querySelectorAll<HTMLElement>('.db-pin:not(.db-was)'))
      const nextPin = remaining.length > 0
        ? remaining[Math.min(Math.max(0, prevIndex), remaining.length - 1)]
        : null
      ;(nextPin ?? liveStage).focus({ preventScroll: true })
    }
  }, [])
  const takeBack = async () => {
    setLeaving(true)
    setStayed(await onTakeBack(word))
    setLeaving(false)
  }
  const trouble = stayed !== null ? `빼지 못했습니다. ${stayed}`
    : way.kind === 'lost' || way.kind === 'refused' ? `아직 남기지 못했습니다. ${way.say}` : standing.say
  return html`
    <div ref=${words} className="db-hand db-said" role="group" aria-label="남긴 말" tabIndex=${-1}>
      <${ElementProperties} inspection=${inspection} word=${word} />
      <p className=${glassOf(say) === undefined ? 'db-quote' : 'db-verdict'}>${say}</p>
      ${inspection && inspection.kind !== 'found' && inspection.kind !== 'changed'
        && way.kind === 'kept' && way.pin.on && html`<p className="db-quote">「${way.pin.on}」</p>`}
      ${way.kind === 'kept' && html`<p className="db-quiet">${by !== undefined && `${by} · `}${formatRelativeTime(way.pin.at)}</p>`}
      <p className="db-note" role="status">${trouble}</p>
      <div className="db-next">
        ${way.kind === 'lost' && html`<button type="button" className="db-key" onClick=${onSend}>다시 보내기</button>`}
        ${standing.offer && html`
          <button type="button" className="db-key" onClick=${standing.offer.send}>${standing.offer.keeper}에게 보내기</button>`}
        ${standing.heardBy !== undefined && conversation(standing.heardBy)}
        <button type="button" className="db-key db-soft" aria-busy=${leaving || way.kind === 'sending'} disabled=${leaving || way.kind === 'sending'} onClick=${takeBack}>
          ${leaving ? '빼는 중' : '빼기'}
        </button>
        <${Close} onClose=${onClose} />
      </div>
    </div>`
}

/** What the beam offers for the place pointed at. */
export function DesignWord({ pinning }: { pinning: Pinning }) {
  const { board, design, pointed, point, leave } = pinning
  const { inspection, arrangement } = pinning.details.value
  const close = () => point(null)
  switch (pointed?.kind) {
    case undefined: return null
    case 'place': return html`<${NewWord} inspection=${inspection} arrangement=${arrangement} tap=${pointed.tap}
      cancelPending=${pointed.pending && (() => point({ ...pointed, pending: undefined }))}
      hearer=${hearerOf(board, design, pointed.place.draft)} onSay=${leave} onClose=${close} />`
    case 'word': return html`<${LeftWord} key=${pointed.word.key} pinning=${pinning} word=${pointed.word}
      inspection=${inspection} onClose=${close} />`
  }
}
