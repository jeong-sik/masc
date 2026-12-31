/** Leaving a word at a place of a picture: the pins in the page, and what the beam offers for the place pointed at. */

import { computed, type ReadonlySignal, type Signal } from '@preact/signals-react'
import {
  useCallback, useEffect, useEffectEvent, useMemo, useRef, useState, type KeyboardEvent, type PointerEvent, type ReactNode,
} from 'react'
import './design-pinning.css'
import { formatRelativeTime } from '../../lib/format-time'
import { html } from '../../lib/html'
import { isDismissEscape, isUnmodifiedKeyDown } from '../../lib/keyboard'
import type { MeasuredElement, Shot, Word } from './design-answers'
import { arrange, ArrangeOptions, ArrangeToggle, carriedBy, MoveHandle, shiftOf, type Arrangement, type Carried } from './design-arrange'
import type { Board } from './design-board'
import { graspOn, type Bench, type Grasp, type Sight, type Tool } from './design-by-hand'
import { NOTHING } from './design-by-hand-changes'
import { ChangeElement, ToolSwitch } from './design-by-hand-panel'
import { Handles } from './design-by-hand-stage'
import { middleOn, type Measurements, type Point } from './design-elements'
import { shotOf, type Lot } from './design-frames'
import { aboutIn, ElementProperties, nameOf, useInspection, type Inspection } from './design-inspect'
import { hearerOf, useStanding } from './design-mail'
import { PinInHand, revealAfterLayout, type Reveal } from './design-pin-handle'
import { saidBy, type Left } from './design-pins'
import { conversation } from './design-request'
import type { Stand } from './design-stand'
import { guardSecondTap, type Tap, type useTouch } from './design-touch'

/** The words that lie ready, each with the colour of its dot. */
const READY = [
  { say: '더 크게', hue: 'amber' },
  { say: '더 작게', hue: 'blue' },
  { say: '답답합니다', hue: 'violet' },
  { say: '빼 주세요', hue: 'red' },
  { say: '이대로 두세요', hue: 'green' },
] as const
export const hueOf = (say: string) => READY.find(ready => ready.say === say)?.hue

type Place = Omit<Word, 'say'> & Pick<Shot, 'picture'>

/** How the pointer let an element go: so far from its place in the picture. `isFree` leaves its turn among its neighbours as it is. */
interface Drop { readonly by: Point; readonly isFree: boolean }

/** The same place on another picture of its page, which can be shorter. */
const placeIn = ({ picture, width, height }: Shot, place: Place): Place =>
  ({ ...place, picture, x: Math.min(place.x, width - 1), y: Math.min(place.y, height - 1) })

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
      readonly pending?: Drop
    }
  | { readonly kind: 'word'; readonly word: Left }

export interface Pinning {
  readonly board: Board
  readonly design: string
  readonly words: readonly Left[]
  readonly pointed: Pointed | null
  readonly details: ReadonlySignal<{ inspection: Inspection; arrangement: Arrangement | null; grasp: Grasp | null }>
  /** What a press on a draft is for. `null` where nobody changes these drafts by hand, and all of it is about words. */
  readonly tool: Tool | null
  /** Goes on with the other tool, at the same element. */
  take(tool: Tool): void
  /** The page of a draft that can be changed by hand. */
  bench(draft: number): Bench | undefined
  /** What the person sees of a draft while they change it by hand. Otherwise they see it as it is. */
  sight(draft: number): Sight | undefined
  /** Whether what the person points at is on this picture of a draft. */
  isOn(draft: number, shot: Shot): boolean
  point(at: Pointed | null): void
  /** Points at a new place, with another tool if there is one for it. A gesture can carry the element away from there. */
  put(place: Place, gesture?: Partial<Drop> & { tap?: Tap; to?: Tool }): void
  readonly reveal: Reveal
  /** Leaves this word where the person points, about the element that they chose there. */
  leave(say: string): void
  takeBack(word: Left): Promise<string | null>
  /** Sends once more what did not get there. */
  send(): void
}

export function usePinning(board: Board, lot: Lot, frame: string, stage: Stand['stage']): Pinning {
  const { pins, mail, elements, hands } = board
  const { design } = lot
  const tool = lot.isChangeable ? hands.tool.value : null
  const [at, setAt] = useState<Pointed | null>(null)
  const pin = useRef(0)
  // Whether opened by a button, a key or a drag, the editor can resize
  // the stage. Read its scroll position before that change invalidates layout.
  const before = useRef<Point | undefined>(undefined)
  const remember = useCallback(() => {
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
  const bench = (draft: number): Bench | undefined => {
    const pages = lot.shown[draft] ?? []
    const own = lot.isChangeable ? pages.find(shot => shot.frame === frame) : undefined
    return own && { hands, hand: hands.of(design, draft), own, pages }
  }
  // A word is about a draft as it is. While one is open, that is what the person sees.
  const isByHand = tool === 'change' && pointed?.kind !== 'word'
  const sight = (draft: number): Sight | undefined => {
    const here = isByHand ? bench(draft) : undefined
    return here?.hand.sight(here.own)
  }
  const position = pointed?.kind === 'place' ? pointed.place : pointed?.word
  const seen = position && sight(position.draft)
  const shot = position?.frame === frame ? seen?.shot ?? shotOf(lot, position.draft, frame) : undefined
  // Every change by hand brings another picture of the page. The place that was chosen on the first one holds on all of them.
  const reading = useInspection(board, design, position && seen ? { ...position, picture: seen.shot.picture } : position, shot?.picture)

  const measuredIn = ({ draft, frame, picture }: Pick<Place, 'draft' | 'frame' | 'picture'>) => {
    const measured = elements.of({ design, draft, frame, picture }).peek()
    return measured.kind === 'here' ? measured : undefined
  }
  /** Leaves an element as far from its place as the pointer carried it over the picture that the person saw. */
  const lay = ({ draft }: Place, item: MeasuredElement, measured: Measurements, { by, isFree }: Drop) => {
    const here = bench(draft)
    if (here) graspOn(here, sight(draft)?.changes ?? NOTHING, measured, item).lay(by, isFree)
  }
  /** We know now what a drag took along that ended before. */
  const makeUp = useEffectEvent((at: Extract<Pointed, { kind: 'place' }>, { by, isFree }: Drop, shot: Shot, result: Inspection) => {
    const found = result?.kind === 'found' ? result : undefined
    const far = found && shiftOf(found.item, shot, by)
    const went = far && (far.x || far.y) ? { by: far, isFree } : undefined
    const mark = found?.item.mark
    const next: Pointed = tool !== null ? { ...at, pending: undefined, place: { ...at.place, picked: mark } }
      : { ...at, pending: undefined, carried: mark !== undefined && went ? carriedBy(mark, went.by) : undefined }
    setAt(current => current === at ? next : current)
    if (tool !== null && found && went) lay(at.place, found.item, found.measured, went)
  })
  useEffect(() => {
    if (at?.kind !== 'place' || !at.pending || !shot) return
    const { pending } = at
    // Only this still-open pin may take up the delayed movement. A new
    // press, a moved pin, a new drawing or Escape supersedes it.
    return reading.subscribe(result => { if (result?.kind !== 'reading') makeUp(at, pending, shot, result) })
  }, [at, reading, shot])
  // A worker reply or a change of ancestor concerns only the selected
  // sheet and the editor. They share one proposal for this element.
  const editable = pointed?.kind === 'place'
  const carried = pointed?.kind === 'place' ? pointed.carried : undefined
  const here = position && isByHand ? bench(position.draft) : undefined
  const own = here?.own, hand = here?.hand, pages = here?.pages, drawn = seen?.changes
  const details = useMemo(() => computed(() => {
    const inspection = reading.value
    const found = editable && inspection?.kind === 'found' ? inspection : null
    return {
      inspection,
      arrangement: found && !isByHand ? arrange(found, remember, carried) : null,
      grasp: found && own && hand && pages && drawn
        ? graspOn({ hands, hand, own, pages }, drawn, found.measured, found.item, () => found.choose(found.item)) : null,
    }
  }), [reading, editable, isByHand, carried, remember, hands, hand, own, pages, drawn])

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
    board, design, words, pointed, point, details, reveal, tool, bench, sight,
    isOn: (draft, { frame, picture }) => position?.draft === draft && position.frame === frame
      && (isByHand || position.picture === picture),
    take(to) {
      if (tool === null || to === tool) return
      hands.tool.value = to
      if (at?.kind !== 'place') return
      const result = reading.peek()
      const picked = result?.kind === 'found' ? result.item.mark : at.place.picked
      const place = { ...at.place, picked }
      const own = to === 'say' ? shotOf(lot, place.draft, frame) : undefined
      if (own === undefined || own.picture === shot?.picture) return point({ kind: 'place', pin: at.pin, place })
      // The word goes to the draft as it is, and there the element can lie somewhere else.
      const item = measuredIn({ ...place, picture: own.picture })?.elements.find(({ mark }) => mark === picked)
      point({ kind: 'place', pin: at.pin, place: { ...placeIn(own, place), ...(item && middleOn(own, item)) } })
    },
    put(place, { by, isFree = false, tap, to } = {}) {
      const { picked } = place
      const pending = picked === undefined && by ? { by, isFree } : undefined
      const next = { kind: 'place' as const, place, pin: pin.current += 1, tap, pending }
      if (tool === null) {
        const went = picked !== undefined && by !== undefined && (by.x !== 0 || by.y !== 0)
        return point({ ...next, carried: went ? carriedBy(picked, by) : undefined })
      }
      const own = to === 'say' ? shotOf(lot, place.draft, frame) : undefined
      point(own === undefined ? next : { ...next, place: placeIn(own, place) })
      if (by === undefined) {
        if (to !== undefined) hands.tool.value = to
        return
      }
      const measured = measuredIn(place), item = measured?.elements.find(({ mark }) => mark === picked)
      if (measured && item) lay(place, item, measured, { by, isFree })
      hands.tool.value = 'change'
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

/** The pin of what the person points at. */
const pointedPin = () => document.querySelector<HTMLElement>('.db-pin:is([data-in-hand], [aria-expanded="true"])')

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
export function DesignPins({ pinning, draft, shot, scale, grip }: {
  pinning: Pinning; draft: number; shot: Shot; scale: number; grip: ReturnType<typeof useTouch>['grip']
}) {
  const { board, words, pointed, point } = pinning
  const open = pointed?.kind === 'word' ? pointed.word.key : undefined
  const here = pinning.isOn(draft, shot)
  const details = here ? pinning.details.value : null
  const inspection = details?.inspection
  const arrangement = details?.arrangement, grasp = details?.grasp
  return html`
    ${wordsOn(words, draft, shot.frame).map(word => html`
      <button
        key=${word.key} type="button" className="db-pin" data-hue=${hueOf(word.say)} data-way=${word.way.kind}
        data-by=${word.by === undefined ? undefined : 'keeper'} data-turned=${turned(word, shot, scale)}
        aria-label=${saidBy(word)} title=${word.by} aria-expanded=${word.key === open}
        style=${{ left: word.x * scale, top: word.y * scale }}
        onClick=${() => point(word.key === open ? null : { kind: 'word', word })}
      ><i aria-hidden="true" /><span>${word.say}</span></button>`)}
    ${pointed?.kind === 'place' && here && (pinning.tool === 'change' ? grasp && html`
      <${Handles}
        key=${pointed.pin} grasp=${grasp} grip=${grip} shot=${shot} at=${pointed.place} scale=${scale} reveal=${pinning.reveal}
      />`
      : arrangement?.open.value ? html`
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

/** Over the words of a question: what they are about. Its numbers are a press away, and stay open for the next place. */
function About({ item, say, numbers, children }: {
  item: MeasuredElement | undefined
  /** Said after the name of the element, or after "this place". */
  say: string
  /** `undefined` where they cannot be folded away. */
  numbers?: Signal<boolean>
  children?: ReactNode
}) {
  return html`
    <div className="db-about">
      <h2>${item ? html`「<span className="db-about-name" title=${nameOf(item)}>${nameOf(item)}</span>」` : '이 자리'}<span>에 ${say}</span></h2>
      ${item && numbers && html`
        <button type="button" aria-expanded=${numbers.value} onClick=${() => {
          numbers.value = !numbers.value
          // The numbers take their room from the page. What they are of stays in sight.
          revealAfterLayout(pointedPin())
        }}>요소 속성</button>`}
      ${children}
    </div>`
}

function NewWord({ pinning, inspection, arrangement, tap, cancelPending, hearer, onSay, onClose }: {
  pinning: Pinning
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
  // Whoever answers a question chooses between pictures. There the words come first. A move is told by its numbers.
  const { origin, numbers } = pinning.board.hands
  const isAsked = pinning.tool === null
  const found = inspection?.kind === 'found' ? inspection.item : undefined
  const isFolded = isAsked && !change && !numbers.value && (found !== undefined || inspection?.kind === 'reading')
  const suggest = arrangement && html`<${ArrangeToggle} arrangement=${arrangement} />`
  const ready = !cancelPending && !changed && (change ? arrangement.ready.value : own.trim() !== '')
  const submit = () => {
    if (ready) onSay([arrangement?.words.peek(), own.trim()].filter(Boolean).join('\n'))
  }
  return html`
    <div className="db-hand db-pin-editor" role="group" aria-label="이 자리에 남길 말" onClickCapture=${guardSecondTap(tap)}>
      <${ToolSwitch} pinning=${pinning} />
      ${isAsked && html`<${About} item=${found} say="남길 말" numbers=${change ? undefined : numbers}>${suggest}<//>`}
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
        : !isFolded && html`
          <${ElementProperties} inspection=${inspection} origin=${origin} move=${change ? arrangement?.edit : undefined}
            preview=${arrangement?.preview}>${!isAsked && suggest}<//>`}
      ${change ? html`<${ArrangeOptions} arrangement=${arrangement} />`
        : html`<div className="db-ready">
        ${READY.map(({ say, hue }) => html`
          <button key=${say} type="button" disabled=${changed || !!cancelPending} className="db-ready-word" data-hue=${hue}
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

function LeftWord({ pinning: { board, design, tool, takeBack: onTakeBack, send: onSend }, word, inspection, onClose }: {
  pinning: Pinning; word: Left; inspection: Inspection; onClose: () => void
}) {
  const { say, by, way } = word
  const standing = useStanding(board, design, way.kind === 'kept' && by === undefined ? way.pin : null)
  const [leaving, setLeaving] = useState(false)
  const [stayed, setStayed] = useState<string | null>(null)
  const words = useRef<HTMLDivElement>(null)
  // The focus comes here, and goes back to the pin — or to a surviving pin / stage when removed.
  useEffect(() => {
    const pin = pointedPin()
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
  // This takes its room from the page, and more of it once the element is known. The word at its place stays in sight.
  const isMeasured = inspection?.kind === 'found'
  useEffect(() => revealAfterLayout(pointedPin()), [isMeasured])
  const takeBack = async () => {
    setLeaving(true)
    setStayed(await onTakeBack(word))
    setLeaving(false)
  }
  const trouble = stayed !== null ? `빼지 못했습니다. ${stayed}`
    : way.kind === 'lost' || way.kind === 'refused' ? `아직 남기지 못했습니다. ${way.say}` : standing.say
  const { origin, numbers } = board.hands
  const isAsked = tool === null
  const about = inspection?.kind === 'found' ? aboutIn(inspection.path, word) : undefined
  return html`
    <div ref=${words} className="db-hand db-said" role="group" aria-label="남긴 말" tabIndex=${-1}>
      ${isAsked && about && html`<${About} item=${about} say="남긴 말" numbers=${numbers} />`}
      ${(!isAsked || !about || numbers.value) && html`<${ElementProperties} inspection=${inspection} origin=${origin} word=${word} />`}
      <p className=${hueOf(say) === undefined ? 'db-quote' : 'db-verdict'}>${say}</p>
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
  const { inspection, arrangement, grasp } = pinning.details.value
  const close = () => point(null)
  switch (pointed?.kind) {
    case undefined: return null
    case 'place': return pinning.tool === 'change' ? html`
      <${ChangeElement} pinning=${pinning} inspection=${inspection} grasp=${grasp} tap=${pointed.tap}><${Close} onClose=${close} /><//>`
      : html`<${NewWord} pinning=${pinning} inspection=${inspection} arrangement=${arrangement} tap=${pointed.tap}
      cancelPending=${pointed.pending && (() => point({ ...pointed, pending: undefined }))}
      hearer=${hearerOf(board, design, pointed.place.draft)} onSay=${leave} onClose=${close} />`
    case 'word': return html`<${LeftWord} key=${pointed.word.key} pinning=${pinning} word=${pointed.word}
      inspection=${inspection} onClose=${close} />`
  }
}
