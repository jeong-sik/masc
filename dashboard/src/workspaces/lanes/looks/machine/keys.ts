/** The keys of the board: red where work piles up, yellow where a turn runs, cream where nobody works. */

import { el, keyed, put } from '../kit/elements'
import type { Faces } from '../kit/faces'
import type { Lighting } from '../kit/lighting'
import { amount, fitLines, fitName, spanOf, tailStart, type Measure } from '../kit/words'
import { MUCH_BACKLOG, type LanesScene, type SceneKeeper } from '../scene'
import type { Cell, Stud } from './board'
import type { Plan } from './plan'
import { FIGURE_ROW, LOW_KEY, plugRow, tagRoom } from './cables'
import { hueOf } from './tints'
import { clamp, drawn, figureFont, keeperFont, textFont } from './type'

/** Minutes after which a turn is long, and the lamps of its dial turn red. */
const LONG_MIN = 30

interface Left { readonly tint: number; readonly count: number; readonly oldestAt: number | null; /** The running turn took some of it. */ readonly taken: boolean }
interface Key { readonly cell: Cell; readonly keeper: SceneKeeper | null; /** How far its plugs reach from its left edge. 0 without any. */ readonly plugs: number; readonly left: readonly Left[]; readonly asks: boolean; readonly index: number }

/** `under`: a large key with a number too wide to stand beside the dial. */
type Side = 'side' | 'under' | 'stack' | 'tall' | 'bare' | 'compact'
interface Dress {
  readonly side: Side
  readonly dial: number
  readonly top: number
  /** So many stacks of discs find room. */
  readonly discs: number
  readonly flap: number
  /** The family of a name stands above what tells the Keeper from it. */
  readonly two: boolean
  /** The face stands right of the plugs, for under them it would be smaller. */
  readonly aside: boolean
}

/** A key has to be this high for a name of two lines, under the face and beside it. */
const HIGH_FOR_TWO = 86
const HIGH_BESIDE = 72
/** From here on the name of a large key stands above its dial. */
const HIGH_FOR_HEAD = 200

/** Size of the name: larger on the few large keys of a small workspace. */
const nameSize = ({ w, h, big }: Cell): number => big ? clamp(18, h * 0.085, 30) : clamp(13.5, Math.min(h * 0.075, w * 0.12), 22)

/** How a key of this size is filled. `side`: the dial at the left, words beside it. `stack`: words under it. */
function dressOf({ cell, plugs, keeper }: Key, measure: Measure): Dress {
  const { w, h, big } = cell, top = plugs === 0 ? 0 : plugRow(h), figures = Math.max(2, String(keeper?.backlog ?? 0).length), name = nameSize(cell)
  // A dial and a separate line of type no longer fit. Keep the cable row
  // free and lay the portrait and waiting count on a single line.
  if (h < top + 24 + name * 1.1 + 6) {
    const count = keeper?.backlog == null ? '–' : keeper.backlog === 0 ? '' : String(keeper.backlog)
    const room = w - 4 - (count === '' ? 0 : measure(count, figureFont(FIGURE_ROW)) + 4)
    const below = Math.min(h - top - 2, room), beside = Math.min(h - 4, room - plugs)
    const aside = plugs > 0 && beside >= 12 && beside > below, start = aside ? 0 : top
    const dial = aside ? beside : below
    return { side: 'compact', dial: dial >= 12 ? dial : 0, top: start, discs: 0, flap: 0, two: false, aside }
  }
  const longer = (room: number) => keeper !== null && tailStart(keeper.name) > 0 && measure(keeper.name, keeperFont(12.5)) > room
  if (big) {
    const from = h >= HIGH_FOR_HEAD ? name + 17 : top === 0 ? 8 : top + 1, foot = h >= HIGH_FOR_HEAD ? 28 : name + 11
    if (w < (figures > 2 ? 260 : 150)) {
      const flap = Math.min((w - 20 - 3 * (figures - 1)) / figures, (h - from - foot) * 0.3, 52), dial = Math.min(h - from - foot - flap * 1.4 - 6, w * 0.57)
      if (dial >= 48) return { side: 'under', dial, top: from, discs: 0, flap, two: false, aside: false }
    }
    const dial = Math.min(h - from - foot, w * 0.57, 300), room = w - dial - 22, flap = Math.min((room - 3 * (figures - 1)) / figures, h * 0.25, 52)
    return { side: 'side', dial, top: from + (h - from - foot - dial) * 0.5, discs: h - 31 - flap * 1.4 - 30 > 38 ? Math.floor(room / 19) : 0, flap, two: false, aside: false }
  }
  const works = keeper !== null && (keeper.activity === 'turning' || (keeper.backlog ?? 0) >= MUCH_BACKLOG)
  const two = h >= HIGH_FOR_TWO && longer(w - 9), foot = name + (two ? 20 : 6)
  if (works && h > w * 1.05 && h - top >= 104) {
    const flap = Math.min(24, (w - (w < 92 ? 16 : 52)) / figures), dial = Math.min(w - 14, h - top - foot - Math.max(36, 14 + flap * 1.4), 120)
    return { side: 'tall', dial, top: top + 6, discs: 0, flap, two, aside: false }
  }
  if (works && w >= 104 && (top === 0 || w >= 122)) {
    const dial = Math.min(h - top - 9, w * 0.46, 150)
    return { side: 'side', dial, top: top === 0 ? (h - dial) / 2 - 1 : top, discs: w - dial > 90 ? 2 : 1, flap: Math.min(24, (w - dial - 24) / figures), two: h >= HIGH_BESIDE && longer(w - dial - 20), aside: false }
  }
  if (works) {
    const dial = Math.max(Math.min(h - top - 21, w * 0.5, 92), Math.min(w * (w >= 88 ? 0.5 : 0.7), h - top - 40))
    return { side: 'stack', dial, top: top === 0 ? 5 : top, discs: 0, flap: clamp(12.5, Math.min((w - dial - 13) / figures, (h - top - 19) / 1.4), 20), two: false, aside: false }
  }
  const from = top > 0 ? top - 1 : 6, below = Math.min(h - from - foot, w - 12, 170), beside = plugs === 0 ? 0 : Math.min(h - 5 - foot, w - plugs - 9), aside = beside > below + 3
  return { side: 'bare', dial: aside ? beside : below, top: aside ? 5 : from + (h - from - foot - below) * 0.42, discs: 0, flap: 0, two, aside }
}

/** Sixty lamps in the rim of a dial, one for each minute of the running turn. */
function lamps(minutes: number | null): SVGElement {
  const m = clamp(0, minutes ?? 0, 60), dashes = (n: number) => `${'.45 .55 '.repeat(n)}0 100`
  const ring = (kind: string, n: number, from: number) => n <= 0 ? '' : `<circle class="${kind}" r="46" pathLength="60" stroke-dasharray="${dashes(n)}" transform="rotate(${-90 + from * 6})"/>`
  return drawn(`<svg class="lamps" viewBox="-50 -50 100 100">${ring('unlit', 60, 0)}${ring('on', Math.min(m, LONG_MIN), 0)}${ring('late', m - LONG_MIN, LONG_MIN)}</svg>`)
}

/** Waiting work as discs, ten to a stack. What a flow brought and nobody took has the colour of the flow. */
function pile(count: number, left: readonly Left[], stacks: number, w: number, h: number): SVGElement | null {
  const runs: { n: number; tint: number | null }[] = []
  let rest = count
  for (const { tint, count: n } of left) for (let q = Math.min(n, rest); q > 0; q -= 10) { runs.push({ n: Math.min(10, q), tint }); rest -= Math.min(10, q) }
  for (; rest > 0; rest -= 10) runs.push({ n: Math.min(10, rest), tint: null })
  // A pile that is cut off would say a smaller number.
  if (runs.length > stacks) return null
  const gap = Math.max(2, w * 0.14), W = runs.length * (w + gap) - gap, H = h * 10 + w * 0.36, ry = w * 0.15
  const body = runs.map(({ n, tint }, s) => {
    const x = s * (w + gap), hue = tint === null ? { main: '#FFF7E6', light: '#E5261B', deep: '#CDBFA3' } : hueOf(tint), foot = H - ry, high = foot - n * h
    const edges = Array.from({ length: n }, (_, i) => `<path d="M${x} ${foot - i * h}a${w / 2} ${ry} 0 0 0 ${w} 0" fill="none" stroke="${hue.deep}" stroke-width=".9"/><path d="M${x + w * 0.34} ${foot - i * h - h + ry}h${w * 0.32}v${h - 1}h${-w * 0.32}Z" fill="${hue.light}"/>`).join('')
    return `<path d="M${x} ${high}V${foot}a${w / 2} ${ry} 0 0 0 ${w} 0V${high}Z" fill="${hue.main}"/>${edges}<ellipse cx="${x + w / 2}" cy="${high}" rx="${w / 2}" ry="${ry}" fill="${hue.main}"/><ellipse cx="${x + w / 2}" cy="${high}" rx="${w * 0.3}" ry="${ry * 0.58}" fill="${hue.light}"/>`
  }).join('')
  return drawn(`<svg class="pile" viewBox="0 0 ${W} ${H}" width="${W}" height="${H}">${body}</svg>`)
}

const digitsOf = (n: number): string => String(n).padStart(2, ' ')

/** Split-flap figures. Only the figures that changed fall. */
function flip(flaps: HTMLElement, n: number): void {
  const text = digitsOf(n), old = [...flaps.children]
  if (old.length !== text.length) { flaps.replaceChildren(...[...text].map((c) => el('b', '', c.trim()))); return }
  ;[...text].forEach((c, i) => { const was = old[i]; if (was !== undefined && was.textContent !== c.trim()) was.replaceWith(el('b', 'fall', c.trim())) })
}

export interface Keys {
  readonly place: (scene: LanesScene, plan: Plan, unix: number) => void
  readonly shine: (light: Lighting) => void
  readonly tick: (unix: number) => void
}

export function keysIn(layer: HTMLElement, faces: Faces, measure: Measure): Keys {
  let clock = 0
  const caps = keyed<Key>(layer, (k) => `${k.index}`, () => el('div', 'key'), (key, cap) => {
    const { cell, keeper } = key
    cap.style.cssText = `left:${cell.x}px;top:${cell.y}px;width:${cell.w}px;height:${cell.h}px`
    const dress = dressOf(key, measure), kind = keeper === null ? 'blank' : [dress.side, cell.big ? 'big' : '', keeper.activity, (keeper.backlog ?? 0) >= MUCH_BACKLOG ? 'hot' : '', key.plugs > 0 ? 'fed' : '', cell.h < LOW_KEY ? 'low' : '', key.asks ? 'waits' : ''].join(' ')
    const made = `${kind}|${keeper?.name}|${Math.round(cell.w)}x${Math.round(cell.h)}|${dress.flap > 0 ? String(keeper?.backlog ?? 0).length : ''}|${cell.big ? Math.round(key.plugs) : ''}|${dress.two}|${dress.aside ? Math.round(key.plugs) : ''}|${dress.side === 'compact' ? dress.dial : ''}`
    if (cap.dataset.made !== made) {
      cap.dataset.made = made
      cap.className = `key ${kind}`
      cap.replaceChildren(...keeper === null ? [] : partsOf(key, keeper, dress))
    }
    if (keeper !== null) fill(cap, key, keeper, dress)
  })

  function partsOf(key: Key, keeper: SceneKeeper, { side, dial, top, flap, two, aside }: Dress): readonly HTMLElement[] {
    if (side === 'compact') {
      const row = el('span', 'compact-row')
      row.style.top = `${top}px`
      if (aside) row.style.left = `${key.plugs}px`
      if (dial > 0) row.append(faces.make(keeper.name, dial))
      const value = el('b', 'count')
      value.style.font = figureFont(FIGURE_ROW)
      value.style.lineHeight = '1'
      row.append(value)
      return [row, ...key.asks && !aside ? [el('span', 'asks', '?')] : []]
    }
    const { cell, plugs, asks } = key, works = side !== 'bare', face = el('span', works ? 'dial' : 'still')
    face.style.cssText = `--d:${dial}px;top:${top}px;padding-left:${aside ? plugs + 1 : 0}px`
    face.append(...works ? [el('i', 'ring')] : [], faces.make(keeper.name, works ? dial * 0.8 : dial))
    /** Where the name begins that stands beside a dial: with it, unless time and figures need the room below. */
    const wordsTop = plugs > 0 ? 25 : Math.max(6, Math.min(top, cell.h - (two ? 83 : 70)))
    const name = el('span', 'name'), at = tailStart(keeper.name), size = nameSize(cell), parts: HTMLElement[] = [face, name], beside = side === 'side' && !cell.big
    const above = cell.big && cell.h >= HIGH_FOR_HEAD, room = beside ? cell.w - dial - 20 : cell.big ? cell.w - (above ? Math.max(13, plugs + 5) + 52 : 18) : cell.w - 9
    if (two) {
      const [upper, lower] = [keeper.name.slice(0, at), keeper.name.slice(at)].map((part) => fitLines(part, room, { from: Math.min(size, 15), to: 12 }, 1, keeperFont, measure))
      name.append(el('s', '', upper?.lines[0] ?? ''), el('b', '', lower?.lines[0] ?? ''))
      name.classList.add('two')
      name.style.fontSize = `${Math.min(upper?.size ?? 12, lower?.size ?? 12)}px`
    } else {
      const fitted = fitName(keeper.name, room, { from: beside ? 15 : size, to: 12 }, keeperFont, measure)
      name.append(...at > 0 && fitted.head !== '' ? [el('s', '', fitted.head)] : [], el('b', '', fitted.tail))
      name.style.fontSize = `${fitted.size}px`
    }
    if (cell.big && !above) name.style.cssText += ';top:auto;bottom:6px'
    else if (cell.big && plugs > 0) name.style.left = `${plugs + 5}px`
    if (beside) name.style.cssText += `;left:${dial + 13}px;top:${wordsTop}px`
    const timeTop = wordsTop + (two ? 30 : 17)
    const hot = (keeper.backlog ?? 0) >= MUCH_BACKLOG
    // From the top of the time to the foot of the figures: see `.stack` in the CSS.
    const stackedRoom = cell.h < LOW_KEY ? (plugs > 0 ? 14 : 5) + 14 + ((keeper.backlog ?? 0) === 0 ? 0 : hot ? flap * 1.4 : 17) + 19 : (plugs > 0 ? 24 : 6) + 58
    // On a small key the figures of the queue come first, and the lamps alone tell the time.
    const timed = side === 'tall' ? !hot || cell.w >= 92 : side === 'side' ? cell.big || cell.h >= timeTop + 49 : cell.w - dial - 10 >= 33 && cell.h >= stackedRoom
    if (works && timed) {
      const time = el('span', 'time')
      if (side === 'side' && !cell.big) time.style.cssText = `left:${dial + 13}px;top:${timeTop}px`
      parts.push(time)
    }
    if (flap > 0 && hot) { const flaps = el('span', 'flaps'); flaps.style.setProperty('--f', `${flap}px`); parts.push(flaps) } else parts.push(el('b', 'count'))
    parts.push(el('span', 'heap'), el('span', 'left'))
    if (cell.big && cell.w - dial - 30 > 130 && (keeper.backlog ?? 0) < MUCH_BACKLOG) { const doing = el('p', 'doing'); doing.style.cssText = `left:${dial + 24}px;top:${(keeper.backlog ?? 0) > 0 ? Math.max(100, top + 4) : top + 4}px;font-size:${clamp(16, cell.w * 0.036, 22)}px`; parts.push(doing) }
    if (asks) face.append(el('span', 'asks', '?'))
    return parts
  }

  function fill(cap: HTMLElement, key: Key, keeper: SceneKeeper, { discs, dial }: Dress): void {
    put(cap.querySelector('.doing'), [keeper.doing, keeper.tail].filter((s) => s !== null).join('\n'))
    const { cell, left } = key, count = keeper.backlog ?? 0, flaps = cap.querySelector<HTMLElement>('.flaps')
    if (flaps !== null) flip(flaps, count)
    put(cap.querySelector('.count'), keeper.backlog === null ? '–' : count > 0 ? String(count) : '')
    const heap = cap.querySelector<HTMLElement>('.heap'), said = `${count}|${discs}|${left.map((l) => `${l.tint}:${l.count}`).join()}`
    if (heap !== null && heap.dataset.said !== said) {
      heap.dataset.said = said
      const h = cell.big ? clamp(2.4, cell.h * 0.023, 5) : clamp(2, cell.h * 0.03, 3.2)
      heap.replaceChildren(pile(count, left, discs, cell.big ? 16.5 : 15, h) ?? '')
    }
    const oldest = [...left].sort((a, b) => Number(a.taken) - Number(b.taken) || (a.oldestAt ?? Infinity) - (b.oldestAt ?? Infinity))[0], tag = cap.querySelector<HTMLElement>('.left')
    if (tag !== null) {
      const words = oldest === undefined || (oldest.oldestAt === null && !oldest.taken) ? '' : oldest.taken || oldest.oldestAt === null ? `${oldest.count}건 작업 중` : `${oldest.count}건 ${spanOf(clock - oldest.oldestAt).n}${spanOf(clock - oldest.oldestAt).unit}째`
      const room = cell.big ? cell.w - dial - 20 : key.plugs > 0 ? 0 : cell.w - dial - 20, fits = words !== '' && measure(words, textFont(12.5)) + 12 <= room && (cell.big || cell.h > 84)
      tag.hidden = !fits
      put(tag, fits ? words : '')
      if (oldest !== undefined) tag.style.setProperty('--c', hueOf(oldest.tint).deep)
    }
    time(cap, key)
  }

  function time(cap: HTMLElement, { keeper }: Key): void {
    const seconds = keeper === null || keeper.turnStartedAt === null || keeper.activity !== 'turning' ? null : clock - keeper.turnStartedAt, minutes = seconds === null ? null : Math.floor(seconds / 60)
    const ring = cap.querySelector<HTMLElement>('.ring')
    if (ring !== null && ring.dataset.m !== String(minutes)) { ring.dataset.m = String(minutes); ring.replaceChildren(lamps(minutes)) }
    const words = cap.querySelector<HTMLElement>('.time')
    if (words === null) return
    const span = seconds === null ? null : spanOf(seconds)
    put(words, span === null ? (keeper?.activity === 'turning' ? '일합니다' : '') : `${span.n}${span.unit}`)
    words.classList.toggle('says', span === null)
    words.classList.toggle('late', minutes !== null && minutes >= LONG_MIN)
  }

  const studs = keyed<{ readonly stud: Stud; readonly keeper: SceneKeeper; readonly asks: boolean }>(layer, ({ stud }) => `${stud.keeper} ${stud.w}`, ({ stud }) => {
    const made = el('div', 'stud')
    made.append(faces.make(stud.keeper, stud.w), el('b', ''))
    return made
  }, ({ stud, keeper, asks }, made) => {
    made.style.cssText = `left:${stud.x}px;top:${stud.y}px;width:${stud.w}px;height:${stud.h}px`
    made.className = `stud ${keeper.activity}${(keeper.backlog ?? 0) > 0 ? ' owed' : ''}${asks ? ' waits' : ''}`
    put(made.lastElementChild, keeper.backlog === null ? '–' : keeper.backlog > 0 ? amount(keeper.backlog) : '')
  })

  return {
    place(scene, plan, unix) {
      clock = unix
      const known = new Map(scene.keepers.map((k) => [k.name, k])), asks = new Set(scene.asks?.map((a) => a.keeper))
      const left = new Map<string, Left[]>(), reach = new Map<string, number>()
      for (const { leads } of plan.cables.trunks) for (const l of leads) reach.set(l.keeper, Math.max(reach.get(l.keeper) ?? 0, l.x + l.r + tagRoom(l.tag)))
      for (const flow of scene.flows ?? []) for (const { end, waiting } of flow.receivers) {
        const [only] = end.keepers
        if (end.keepers.length === 1 && only !== undefined && waiting !== null && waiting.count > 0) left.set(only, [...left.get(only) ?? [], { tint: flow.tint, count: waiting.count, oldestAt: waiting.oldestAt, taken: waiting.takenBy?.includes(only) === true }])
      }
      caps.sync(plan.board.cells.map((cell, index) => ({ cell, index, keeper: known.get(cell.keeper ?? '') ?? null, plugs: Math.max(0, (reach.get(cell.keeper ?? '') ?? cell.x) - cell.x), left: left.get(cell.keeper ?? '') ?? [], asks: asks.has(cell.keeper ?? '') })))
      studs.sync(plan.board.studs.flatMap((stud) => { const keeper = known.get(stud.keeper); return keeper === undefined ? [] : [{ stud, keeper, asks: asks.has(stud.keeper) }] }))
    },
    shine(light) {
      caps.each(({ keeper }, cap) => {
        cap.classList.toggle('dim', !light.whole && (keeper === null || !light.keeper(keeper.name)))
        cap.classList.toggle('near', keeper !== null && light.near === keeper.name)
      })
      studs.each(({ stud }, made) => {
        made.classList.toggle('dim', !light.whole && !light.keeper(stud.keeper))
        made.classList.toggle('lit', !light.whole && light.keeper(stud.keeper))
        made.classList.toggle('near', light.near === stud.keeper)
      })
    },
    tick(unix) {
      clock = unix
      caps.each((key, cap) => { time(cap, key) })
    },
  }
}
