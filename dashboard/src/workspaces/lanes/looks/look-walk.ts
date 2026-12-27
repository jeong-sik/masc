/**
 * The way into a look without a pointer: one tab stop that walks through the questions, the flows and the Keepers.
 *
 * A screen reader hears the same list with the numbers that count. The look itself is a picture to it.
 */

import { useEffect, useId, useMemo, useRef, useState, type KeyboardEvent as ReactKeyboardEvent, type RefObject } from 'react'
import { html } from '../../../lib/html'
import { isUnmodifiedKeyDown } from '../../../lib/keyboard'
import { ACTIVITY_WORD } from '../../../lib/keeper-activity'
import type { Box, Thing } from '../../../flow-views/look'
import { formatRelativeTimeKo } from '../../../patchbay/patchbay-model'
import { GONE, silentText } from './look-card-words'
import { useEachFrame } from './look-hang'
import { lengthText } from '../../../flow-views/duration'
import { countedSpan, type ReadUntil } from './look-parts'
import { isGone, turnSeconds, type FlowScene, type SceneAsk, type SceneFlow, type SceneKeeper } from '../../../flow-views/scene'

interface Stop {
  readonly thing: Thing
  readonly text: string
  /** What a person types to come to it. */
  readonly name: string
}

const said = (parts: readonly (string | false | null)[]) => parts.filter((part) => typeof part === 'string').join(', ')

const askText = ({ keeper, text, questionCount, canAnswer }: SceneAsk) => said([
  keeper, text, questionCount > 1 && `질문 ${questionCount}개`, !canAnswer && '답할 권한 없음',
])

const flowText = (flow: SceneFlow, dayStartsAt: number, until: number | null, now: number) => said([
  flow.name,
  !flow.on && '꺼짐',
  flow.lost !== null && `${formatRelativeTimeKo(flow.lost.at, now)} 전하지 못함`,
  ...flow.receivers.filter(({ end }) => isGone(end)).map(({ end }) => `${GONE} ${end.title}`),
  ...flow.lines.map((line) => silentText(line)),
  flow.lines.length > 0 && flow.delivered === null && '전달 모름',
  flow.day !== null && flow.delivered !== null && `${countedSpan(flow.day, dayStartsAt, until)} ${flow.delivered}건`,
  flow.lines.length > 0 && flow.waiting === null && '대기 모름',
  flow.waiting !== null && flow.waiting.count > 0 && `대기 ${flow.waiting.count}`,
])

function keeperText(keeper: SceneKeeper, now: number) {
  const seconds = turnSeconds(keeper, now)
  return said([
    keeper.name,
    seconds === null ? ACTIVITY_WORD[keeper.activity] : `턴 ${lengthText(seconds)}째`,
    keeper.backlog === null ? '대기 모름' : keeper.backlog > 0 && `대기 ${keeper.backlog}`,
    keeper.scheduled !== null && keeper.scheduled > 0 && `예약 ${keeper.scheduled}`,
  ])
}

function stopsOf(scene: FlowScene, now: number, until: ReadUntil): readonly { readonly name: string; readonly stops: readonly Stop[] }[] {
  return [
    { name: '질문', stops: (scene.asks ?? []).map((ask) => ({ thing: { kind: 'ask' as const, id: ask.id }, name: ask.keeper, text: askText(ask) })) },
    { name: '흐름', stops: (scene.flows ?? []).map((flow) => ({ thing: { kind: 'flow' as const, id: flow.id }, name: flow.name, text: flowText(flow, scene.dayStartsAt, until.flows, now) })) },
    { name: 'Keeper', stops: scene.keepers.map((keeper) => ({ thing: { kind: 'keeper' as const, id: keeper.name }, name: keeper.name, text: keeperText(keeper, now) })) },
  ].filter(({ stops }) => stops.length > 0)
}

const keyOf = ({ kind, id }: Thing) => `${kind}:${id}`

interface Walk {
  readonly stops: readonly Stop[]
  /** Where the keys went last, to go back to when it was gone for a while. */
  readonly wanted: string | null
  readonly key: string | null
}

/** What is gone leaves its place to the next that is still there. */
function stillAt(walk: Walk, stops: readonly Stop[]): string | null {
  const there = new Set(stops.map((stop) => keyOf(stop.thing)))
  if (walk.wanted !== null && there.has(walk.wanted)) return walk.wanted
  const before = walk.stops.map((stop) => keyOf(stop.thing))
  const at = walk.key === null ? -1 : before.indexOf(walk.key)
  if (at === -1) return null
  return before.slice(at).find((key) => there.has(key)) ?? before.slice(0, at).reverse().find((key) => there.has(key)) ?? null
}

/** How long letters typed one after another make one name. */
const TYPING_MS = 700

/** The next stop whose name begins so, from the one after `from` and round. More letters may stay where they are. */
function typedStop(stops: readonly Stop[], from: number, typed: string): number {
  const begins = (i: number) => stops[i]?.name.toLocaleLowerCase().startsWith(typed) === true
  const order = stops.map((_, i) => (from + (typed.length === 1 ? 1 : 0) + i) % stops.length)
  return order.find(begins) ?? -1
}

export function LookWalk({ scene, now, until, onReach, onOpen }: {
  readonly scene: FlowScene
  /** Unix seconds when the scene was built. The list is not read out again each second. */
  readonly now: number
  readonly until: ReadUntil
  /** The thing the keys are at while the list has the focus, else null. */
  readonly onReach: (thing: Thing | null) => void
  readonly onOpen: (thing: Thing) => void
}) {
  const id = useId()
  const groups = useMemo(() => stopsOf(scene, now, until), [scene, now, until])
  const stops = useMemo(() => groups.flatMap((group) => group.stops), [groups])
  const [walk, setWalk] = useState<Walk>({ stops, wanted: null, key: null })
  if (walk.stops !== stops) setWalk({ stops, wanted: walk.wanted, key: stillAt(walk, stops) })
  const inside = useRef(false)
  const index = Math.max(0, stops.findIndex((stop) => keyOf(stop.thing) === walk.key))
  const here = stops[index]?.thing ?? null
  const hereKey = here === null ? null : keyOf(here)

  const go = (next: number) => {
    const stop = stops[next]
    if (stop !== undefined) setWalk({ stops, wanted: keyOf(stop.thing), key: keyOf(stop.thing) })
  }
  useEffect(() => { if (inside.current) onReach(here) }, [hereKey])

  const typing = useRef({ letters: '', at: 0 })
  /** Letters go to a name, as in every list of the system. */
  const type = (letter: string): boolean => {
    const { letters, at } = typing.current
    const on = performance.now() - at < TYPING_MS
    if (letter === ' ' && !on) return false
    const typed = `${on ? letters : ''}${letter.toLocaleLowerCase()}`
    typing.current = { letters: typed, at: performance.now() }
    go(typedStop(stops, index, typed))
    return true
  }
  /** The first of this group, or of the one after or before it. */
  const groupStart = (way: 1 | -1): number => {
    let start = 0
    const starts = groups.map((group) => { const at = start; start += group.stops.length; return at })
    return way === 1 ? starts.find((at) => at > index) ?? stops.length - 1 : starts.filter((at) => at < index).at(-1) ?? 0
  }

  const onKeyDown = (event: ReactKeyboardEvent) => {
    if (!isUnmodifiedKeyDown(event)) return
    if (event.key.length === 1 && type(event.key)) { event.preventDefault(); return }
    const last = stops.length - 1
    switch (event.key) {
      case 'ArrowDown': case 'ArrowRight': go(Math.min(index + 1, last)); break
      case 'ArrowUp': case 'ArrowLeft': go(Math.max(index - 1, 0)); break
      case 'Home': go(0); break
      case 'End': go(last); break
      case 'PageDown': go(groupStart(1)); break
      case 'PageUp': go(groupStart(-1)); break
      case 'Enter': case ' ': if (here !== null) onOpen(here); break
      default: return
    }
    event.preventDefault()
  }

  let place = 0
  return html`
    <div
      className="lk-walk"
      role="listbox"
      tabIndex=${0}
      aria-label="질문, 흐름, Keeper"
      aria-activedescendant=${stops.length === 0 ? undefined : `${id}-${index}`}
      onKeyDown=${onKeyDown}
      onFocus=${() => { inside.current = true; onReach(here) }}
      onBlur=${() => { inside.current = false; onReach(null) }}
    >
      ${groups.map((group) => html`
        <div key=${group.name} role="group" aria-label=${group.name}>
          ${group.stops.map((stop) => {
            const i = place++
            return html`<div key=${keyOf(stop.thing)} id=${`${id}-${i}`} role="option" aria-selected=${i === index}>${stop.text}</div>`
          })}
        </div>
      `)}
    </div>
  `
}

const RING_LEAST_PX = 28
/** The ring and its rim stand this far outside the thing. */
const RING_RIM_PX = 9

/** The keyboard's ring around the thing it reached, whole also at the edge. Hidden while the look has no place for it. */
export function ReachedRing({ stage, boxOf }: { readonly stage: RefObject<HTMLElement | null>; readonly boxOf: () => Box | null }) {
  const ring: RefObject<HTMLDivElement | null> = useRef<HTMLDivElement>(null)
  useEachFrame(() => {
    if (ring.current === null || stage.current === null) return
    const box = boxOf()
    ring.current.hidden = box === null
    if (box === null) return
    const [left, width] = ringSpan(box.x, box.width, stage.current.clientWidth)
    const [top, height] = ringSpan(box.y, box.height, stage.current.clientHeight)
    Object.assign(ring.current.style, { transform: `translate(${left}px, ${top}px)`, width: `${width}px`, height: `${height}px` })
  })
  return html`<div ref=${ring} className="lk-ring" data-testid="lanes-look-ring" aria-hidden="true"></div>`
}

/** From where, and how far. */
function ringSpan(from: number, size: number, room: number): readonly [number, number] {
  const wide = Math.max(size, RING_LEAST_PX), start = from - (wide - size) / 2
  const first = Math.max(RING_RIM_PX, Math.min(start, room - RING_RIM_PX - RING_LEAST_PX))
  const last = Math.min(room - RING_RIM_PX, Math.max(start + wide, RING_RIM_PX + RING_LEAST_PX))
  return [first, last - first]
}
