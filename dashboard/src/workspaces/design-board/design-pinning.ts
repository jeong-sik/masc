/** Leaving a word at a place of a picture: the pins in the page, and what the beam offers for the place pointed at. */

import { useEffect, useMemo, useRef, useState, type KeyboardEvent, type PointerEvent } from 'react'
import './design-pinning.css'
import { formatRelativeTime } from '../../lib/format-time'
import { html } from '../../lib/html'
import { isDismissEscape, isUnmodifiedKeyDown } from '../../lib/keyboard'
import type { Shot, Word } from './design-answers'
import { arrange, ArrangeOptions, ArrangeToggle, MoveHandle, suggested, type Arrangement } from './design-arrange'
import type { Board } from './design-board'
import { shotOf, type Lot } from './design-frames'
import { ElementProperties, SelectionBox, useInspection, type Inspection } from './design-inspect'
import type { Left } from './design-pins'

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
export type Pointed = { readonly kind: 'place'; readonly place: Place } | { readonly kind: 'word'; readonly word: Left }

export interface Pinning {
  readonly words: readonly Left[]
  readonly pointed: Pointed | null
  readonly inspection: Inspection
  readonly arrangement: Arrangement | null
  point(at: Pointed | null): void
  /** Leaves this word where the person points. */
  leave(say: string): void
  takeBack(word: Left): Promise<string | null>
  /** Sends once more what did not get there. */
  send(): void
}

export function usePinning({ pins, line }: Board, lot: Lot, frame: string): Pinning {
  const { design } = lot
  const [at, point] = useState<Pointed | null>(null)
  useEffect(() => { void pins.send(design) }, [pins, design])
  const words = pins.of(design)
  // A word is shown as it is now, and no more when it is gone.
  const word = at?.kind === 'word' ? words.find(({ key }) => key === at.word.key) : undefined
  const pointed = at?.kind !== 'word' ? at : word === undefined ? null : { kind: 'word' as const, word }
  const position = pointed?.kind === 'place' ? pointed.place : pointed?.word
  const shown = position?.frame === frame ? shotOf(lot, position.draft, frame)?.picture : undefined
  const inspection = useInspection(line, design, position, shown)
  const editable = pointed?.kind === 'place' && inspection?.kind === 'found' ? inspection : null
  const arrangement = useMemo(() => editable && arrange(editable), [editable])

  const pointing = pointed !== null
  useEffect(() => {
    if (!pointing) return
    const close = (event: globalThis.KeyboardEvent) => {
      if (!isDismissEscape(event)) return
      event.preventDefault()
      point(null)
    }
    window.addEventListener('keydown', close)
    return () => window.removeEventListener('keydown', close)
  }, [pointing])

  return {
    words, pointed, point, inspection, arrangement,
    leave(say) {
      if (at?.kind !== 'place' || inspection?.kind === 'changed') return
      pins.leave(design, { ...at.place, say })
      point(null)
    },
    takeBack: word => pins.takeBack(design, word),
    send: () => { void pins.send(design) },
  }
}

const within = (at: number, size: number) => Math.round(Math.max(0, Math.min(size - 1, at)))

/** A point of the window as a place of the page that is drawn in this box, in the page's own pixels. A page that has no
 *  size on the screen yet has no places. */
export function placeOn({ width, height, frame, picture }: Shot, box: DOMRect, left: number, top: number) {
  if (box.width === 0 || box.height === 0) return null
  return {
    frame, picture,
    x: within(((left - box.left) / box.width) * width, width),
    y: within(((top - box.top) / box.height) * height, height),
  }
}

/** From here to the right edge a tag has no room, so it hangs to the left. */
const TAG_ROOM = 168

const MOVES: Readonly<Record<string, readonly [number, number]>> = {
  ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1],
}

/** Where the pointer can travel before any part of the pin leaves the stage. */
function travel({ currentTarget, clientX, clientY }: PointerEvent<HTMLButtonElement>) {
  const stage = currentTarget.closest<HTMLElement>('.db-stage')
  if (!stage) return null
  const bounds = stage.getBoundingClientRect()
  const handle = currentTarget.getBoundingClientRect()
  return new DOMRect(bounds.left + stage.clientLeft + clientX - handle.left,
    bounds.top + stage.clientTop + clientY - handle.top,
    Math.max(0, stage.clientWidth - handle.width), Math.max(0, stage.clientHeight - handle.height))
}

interface Grip {
  readonly id: number
  readonly left: number
  readonly top: number
  readonly view: DOMRect | null
  clientX: number
  clientY: number
  shown: { x: number; y: number }
  frame: number | null
}

/** The pin in the person's hand. It can be drawn to another place, or moved with the arrow keys. */
function PinInHand({ shot, scale, at, onMove, measured }: {
  shot: Shot; scale: number; at: Place; onMove: (to: { x: number; y: number }) => void; measured: boolean
}) {
  const pin = useRef<HTMLButtonElement>(null)
  /** How far from the place the finger took it. */
  const grip = useRef<Grip | null>(null)
  useEffect(() => () => {
    if (grip.current?.frame != null) cancelAnimationFrame(grip.current.frame)
  }, [])
  useEffect(() => {
    pin.current?.focus({ preventScroll: true })
  }, [at.x, at.y])
  useEffect(() => {
    // The beam has grown for the words, and may cover the place.
    pin.current?.scrollIntoView({ block: 'nearest', inline: 'nearest' })
  }, [at.x, at.y, measured])
  // Only the drop changes the inspected point. At a zoomed edge the
  // stage may have scrolled since the last move, so read the current box.
  const target = (held: Grip, { clientX, clientY }: Pick<Grip, 'clientX' | 'clientY'> = held) => {
    const box = pin.current?.parentElement?.getBoundingClientRect()
    return box ? placeOn(shot, box, clientX - held.left, clientY - held.top) : null
  }
  const preview = (held: Grip, afterScroll = false) => {
    const to = target(held)
    if (!to || !pin.current) return
    // With a still pointer, follow the sheet until it no longer moves
    // under the pin. Each frame uses the same coordinates as a drop.
    if (afterScroll && to.x === held.shown.x && to.y === held.shown.y) return
    held.shown = to
    pin.current.style.transform = `translate(${(to.x - at.x) * scale}px, ${(to.y - at.y) * scale}px)`
    const { view, clientX, clientY } = held
    if (!view || held.frame !== null) return
    if (clientX >= view.left && clientX <= view.right && clientY >= view.top && clientY <= view.bottom) return
    held.frame = requestAnimationFrame(() => {
      held.frame = null
      if (grip.current !== held || !pin.current) return
      pin.current.scrollIntoView({ block: 'nearest', inline: 'nearest', behavior: 'instant' })
      preview(held, true)
    })
  }
  const release = (event: PointerEvent<HTMLButtonElement>) => {
    if (grip.current?.id !== event.pointerId) return
    if (grip.current.frame !== null) cancelAnimationFrame(grip.current.frame)
    event.currentTarget.style.transform = ''
    grip.current = null
  }
  return html`
    <button
      ref=${pin} type="button" className="db-pin" data-in-hand="true" aria-label="핀. 화살표 키로 옮기고 엔터로 말을 고릅니다"
      style=${{ left: at.x * scale, top: at.y * scale }}
      onPointerDown=${(event: PointerEvent<HTMLButtonElement>) => {
        if (event.button !== 0 || grip.current) return
        const box = event.currentTarget.parentElement?.getBoundingClientRect()
        if (!box?.width || !box.height) return
        grip.current = {
          id: event.pointerId, view: travel(event), frame: null,
          clientX: event.clientX, clientY: event.clientY, shown: at,
          left: event.clientX - box.left - at.x * box.width / shot.width,
          top: event.clientY - box.top - at.y * box.height / shot.height,
        }
        event.currentTarget.setPointerCapture(event.pointerId)
      }}
      onPointerMove=${(event: PointerEvent<HTMLButtonElement>) => {
        const held = grip.current
        if (held?.id !== event.pointerId) return
        held.clientX = event.clientX
        held.clientY = event.clientY
        preview(held)
      }}
      onPointerUp=${(event: PointerEvent<HTMLButtonElement>) => {
        if (grip.current?.id !== event.pointerId) return
        const to = target(grip.current, event)
        release(event)
        if (to && (to.x !== at.x || to.y !== at.y)) onMove(to)
      }}
      onPointerCancel=${release}
      onLostPointerCapture=${release}
      onKeyDown=${(event: KeyboardEvent<HTMLButtonElement>) => {
        const move = MOVES[event.key]
        if (move === undefined && event.key !== 'Enter') return
        event.preventDefault()
        if (move === undefined) { document.querySelector<HTMLElement>('.db-ready > button')?.focus(); return }
        const by = event.shiftKey ? 40 : 8
        onMove({ x: within(at.x + move[0] * by, shot.width), y: within(at.y + move[1] * by, shot.height) })
      }}
    ><i aria-hidden="true" /></button>`
}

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
    if (event.key !== ' ' && event.key !== 'Enter') return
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
      aria-label=${`앞 시안에 남긴 말: ${word.say}. 누르고 있으면 앞 시안이 보입니다`} title="누르고 있으면 앞 시안이 보입니다"
      style=${{ left: word.x * scale, top: Math.min(word.y, shot.height - 1) * scale }}
      ...${holding(() => onHold(word.key), () => onHold(null))}
    ><span>${word.say}</span></button>`)}`
}

/** The pins in the page of one draft. */
export function DesignPins({ pinning, draft, shot, scale }: { pinning: Pinning; draft: number; shot: Shot; scale: number }) {
  const { words, pointed, point, inspection, arrangement } = pinning
  const open = pointed?.kind === 'word' ? pointed.word.key : undefined
  const at = pointed?.kind === 'place' ? pointed.place : pointed?.word
  return html`
    ${inspection?.kind === 'found' && at?.draft === draft && at.frame === shot.frame && at.picture === shot.picture && html`
      <span className="db-selection-layer"><${SelectionBox} item=${inspection.item} shot=${shot} /></span>`}
    ${wordsOn(words, draft, shot.frame).map(word => html`
      <button
        key=${word.key} type="button" className="db-pin" data-glass=${glassOf(word.say)} data-way=${word.way.kind}
        data-turned=${turned(word, shot, scale)}
        aria-label=${`남긴 말: ${word.say}`} aria-expanded=${word.key === open}
        style=${{ left: word.x * scale, top: word.y * scale }}
        onClick=${() => point(word.key === open ? null : { kind: 'word', word })}
      ><span>${word.say}</span><i aria-hidden="true" /></button>`)}
    ${pointed?.kind === 'place' && pointed.place.draft === draft && pointed.place.frame === shot.frame
      && pointed.place.picture === shot.picture && (arrangement?.edit.value
      ? html`<${MoveHandle} arrangement=${arrangement} shot=${shot} at=${pointed.place} />`
      : html`
      <${PinInHand}
        shot=${shot} scale=${scale} at=${pointed.place} measured=${inspection?.kind === 'found'}
        onMove=${({ x, y }: { x: number; y: number }) => point({ kind: 'place', place: { ...pointed.place, x, y } })}
      />`)}`
}

function Close({ onClose }: { onClose: () => void }) {
  return html`
    <button type="button" className="db-sign" aria-label="그만두기" title="그만두기" onClick=${onClose}>
      <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M6 6l12 12M18 6 6 18" /></svg>
    </button>`
}

function NewWord({ inspection, arrangement, onSay, onClose }: {
  inspection: Inspection; arrangement: Arrangement | null; onSay: (say: string) => void; onClose: () => void
}) {
  const [own, setOwn] = useState('')
  const change = arrangement?.edit.value
  const request = arrangement && change ? suggested(arrangement, change) : ''
  const said = [request, own.trim()].filter(Boolean).join('\n')
  const changed = inspection?.kind === 'changed'
  const ready = !changed && (change ? request !== '' : said !== '')
  return html`
    <div className="db-hand" role="group" aria-label="이 자리에 남길 말">
      ${changed
        ? html`<p className="db-inspect" role="status">그림이 바뀌었습니다. 메모를 남길 위치를 다시 골라 주세요.</p>`
        : html`<${ElementProperties} inspection=${inspection} compact=${!!change}>
            ${arrangement && html`<${ArrangeToggle} edit=${arrangement.edit} />`}
          <//>`}
      ${change ? html`<${ArrangeOptions} arrangement=${arrangement} words=${request} />`
        : html`<div className="db-ready">
        ${READY.map(({ say, glass }) => html`
          <button key=${say} type="button" disabled=${changed} className="db-ready-word" data-glass=${glass} onClick=${() => onSay(say)}>
            <i aria-hidden="true" />${say}
          </button>`)}
      </div>`}
      <div className="db-say">
        <textarea
          className="db-words" rows="1" aria-label="직접 쓰기" placeholder=${change ? '추가 메모' : '직접 쓰기'} enterKeyHint="send" value=${own}
          onInput=${(event: { currentTarget: HTMLTextAreaElement }) => setOwn(event.currentTarget.value)}
          onKeyDown=${(event: KeyboardEvent) => {
            if (event.key !== 'Enter' || !isUnmodifiedKeyDown(event)) return
            event.preventDefault()
            if (ready) onSay(said)
          }}
        ></textarea>
        <button type="button" className="db-key" disabled=${!ready} onClick=${() => onSay(said)}>${change ? '제안 남기기' : '남기기'}</button>
        <${Close} onClose=${onClose} />
      </div>
    </div>`
}

function LeftWord({ word: { say, way }, inspection, onTakeBack, onSend, onClose }: {
  word: Left; inspection: Inspection; onTakeBack: () => Promise<string | null>; onSend: () => void; onClose: () => void
}) {
  const [leaving, setLeaving] = useState(false)
  const [stayed, setStayed] = useState<string | null>(null)
  const words = useRef<HTMLDivElement>(null)
  // The focus comes here, and goes back to the pin.
  useEffect(() => {
    const pin = document.querySelector<HTMLElement>('.db-pin[aria-expanded="true"]')
    words.current?.focus({ preventScroll: true })
    return () => pin?.focus({ preventScroll: true })
  }, [])
  const takeBack = async () => {
    setLeaving(true)
    setStayed(await onTakeBack())
    setLeaving(false)
  }
  const trouble = stayed !== null ? `빼지 못했습니다. ${stayed}`
    : way.kind === 'lost' || way.kind === 'refused' ? `아직 남기지 못했습니다. ${way.say}` : null
  return html`
    <div ref=${words} className="db-hand db-said" role="group" aria-label="남긴 말" tabIndex=${-1}>
      <${ElementProperties} inspection=${inspection} />
      <p className=${glassOf(say) === undefined ? 'db-quote' : 'db-verdict'}>${say}</p>
      ${inspection && inspection.kind !== 'found' && inspection.kind !== 'changed'
        && way.kind === 'kept' && way.pin.on && html`<p className="db-quote">「${way.pin.on}」</p>`}
      ${way.kind === 'kept' && html`<p className="db-quiet">${formatRelativeTime(way.pin.at)}</p>`}
      <p className="db-note" role="status">${trouble}</p>
      <div className="db-next">
        ${way.kind === 'lost' && html`<button type="button" className="db-key" onClick=${onSend}>다시 보내기</button>`}
        <button type="button" className="db-key db-soft" disabled=${leaving || way.kind === 'sending'} onClick=${takeBack}>
          ${leaving ? '빼는 중' : '빼기'}
        </button>
        <${Close} onClose=${onClose} />
      </div>
    </div>`
}

/** What the beam offers for the place pointed at. */
export function DesignWord({ pinning: { pointed, point, leave, takeBack, send, inspection, arrangement } }: { pinning: Pinning }) {
  const close = () => point(null)
  switch (pointed?.kind) {
    case undefined: return null
    case 'place': return html`<${NewWord} inspection=${inspection} arrangement=${arrangement} onSay=${leave} onClose=${close} />`
    case 'word': {
      const { word } = pointed
      return html`<${LeftWord} key=${word.key} word=${word} inspection=${inspection}
        onTakeBack=${() => takeBack(word)} onSend=${send} onClose=${close} />`
    }
  }
}
