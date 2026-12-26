/** The words of the rows: who works, for how long, what waits, and what the flows left there. */

import { at, el, keyed, put } from '../kit/elements'
import type { Faces } from '../kit/faces'
import type { Lighting } from '../kit/lighting'
import { amount, fitName, spanOf, type Measure } from '../kit/words'
import { MUCH_BACKLOG, type SceneKeeper } from '../scene'
import type { Left } from './beams'
import { FACE } from './fonts'
import { CHOIR_FACE, CHOIR_STEP, choirFaces, type Plan } from './plan'
import { rowParts, standAlone } from './rows'
import type { WaxRule } from './scales'
import type { Row } from './seats'
import { tintOf } from './tints'

/** A turn this long is worth a look. */
const LONG_TURN = 1800
const FULL_RING = 2400
/** Work that has waited this long is worth a look. */
const LONG_WAIT = 1800
const FULL_CONTEXT = 85

/** In small rows the size of the number follows it, so that much is found without reading all of them. */
const smallFigure = (backlog: number) => 19 + 15 * Math.min(1, backlog / MUCH_BACKLOG)

export interface RowLabels {
  readonly place: (plan: Plan, keepers: ReadonlyMap<string, SceneKeeper>) => void
  readonly tick: (unix: number) => void
  readonly shine: (plan: Plan, shine: Lighting) => void
}

export const spanInto = (element: Element | null, seconds: number, before: string, after: string): void => {
  if (element === null) return
  const { n, unit } = spanOf(seconds), text = `${before}${n}${unit}${after}`
  if (element.textContent !== text) element.replaceChildren(before, el('b', '', String(n)), unit + after)
}

const waits = (keeper: SceneKeeper) => (keeper.backlog ?? 0) > 0

function stateOf(keeper: SceneKeeper): string {
  switch (keeper.activity) {
    case 'turning': return '작업 중'
    case 'down': return '멈춤'
    case 'unobserved': return '모름'
    case 'idle':
    case 'resting': return waits(keeper) ? '턴 없음' : '쉼'
  }
}

/** Only work that nobody came for is late. What a turn works on has no age here, and what is not known is no alarm. */
const isLate = ({ taken, oldestAt }: Left, unix: number): boolean => taken === false && oldestAt !== null && unix - oldestAt >= LONG_WAIT

function sayLeft(element: Element | null, left: Left, unix: number): void {
  const { count, oldestAt, taken, lost } = left
  if (element === null) return
  if (lost) put(element, count === 0 ? '못 받음' : `못 받음 · ${amount(count)}건 ${taken === true ? '작업 중' : '대기'}`)
  else if (taken === true || oldestAt === null) {
    const after = taken === true ? '건 작업 중' : '건 대기'
    if (element.textContent !== amount(count) + after) element.replaceChildren(el('b', '', amount(count)), after)
  } else {
    const { n, unit } = spanOf(unix - oldestAt), text = `${amount(count)}건 ${n}${unit}째`
    if (element.textContent !== text) element.replaceChildren(el('b', '', amount(count)), '건 ', el('b', '', String(n)), `${unit}째`)
  }
}

/** The second thing worth knowing of a Keeper: what flows left there, where no light has room to say it, or a context that is nearly full. */
function beside(element: Element | null, left: Left | undefined, context: number | null, unix: number): void {
  if (element === null) return
  element.classList.toggle('lost', left?.lost === true)
  if (left !== undefined) sayLeft(element, left, unix)
  else if (context === null || context < FULL_CONTEXT) element.replaceChildren()
  else if (element.textContent !== `컨텍스트 ${context}%`) element.replaceChildren('컨텍스트 ', el('b', '', String(context)), '%')
}

function ring(): SVGElement {
  const made = document.createElementNS('http://www.w3.org/2000/svg', 'svg')
  made.setAttribute('viewBox', '0 0 100 100')
  for (const name of ['track', 'gone']) {
    const circle = document.createElementNS('http://www.w3.org/2000/svg', 'circle')
    for (const [key, value] of [['cx', '50'], ['cy', '50'], ['r', '46.6'], ['pathLength', '100'], ['class', name]] as const) circle.setAttribute(key, value)
    made.append(circle)
  }
  return made
}

export function rowLabels(layer: HTMLElement, faces: Faces, measure: Measure, completeNames: Set<string>): RowLabels {
  let known: ReadonlyMap<string, SceneKeeper> = new Map(), inside: ReadonlyMap<string, Left> = new Map(), alone = true
  let wax: WaxRule = { length: () => 0, full: 0 }

  const rows = keyed<Row & { readonly name: string }>(layer, (r) => `${r.name} ${r.face} ${r.large} ${r.keeper === null ? r.choir.join() : ''}`, (r) => {
    if (r.keeper === null) return el('div', 'row choir', ...choirFaces(r).map((name, i) => { const face = faces.make(name, CHOIR_FACE); face.style.left = `${i * CHOIR_STEP}px`; return face }), el('span', 'count'))
    const seat = el('div', 'seat', faces.make(r.keeper, r.face * 0.84))
    seat.prepend(ring())
    return el('div', r.large ? 'row large' : 'row', seat, el('div', 'who', el('strong', '', el('span', ''), ''), el('em', 'time'), el('em', 'context')), el('b', 'count'), ...(r.large ? [el('small', 'what', '')] : []))
  }, (r, element) => {
    at(element, r.x, r.y)
    element.style.width = `${r.w}px`
    element.style.height = `${r.h}px`
    if (r.keeper === null) {
      put(element.querySelector('.count'), `외 ${r.choir.length}명`)
      return
    }
    const keeper = known.get(r.keeper)
    if (keeper === undefined) return
    const { who, number } = rowParts(r, alone, keeper.backlog, wax), seat = element.querySelector<HTMLElement>('.seat'), text = element.querySelector<HTMLElement>('.who')
    if (seat !== null) seat.style.width = seat.style.height = `${r.face}px`
    if (text !== null) { text.style.left = `${who.x - r.x}px`; text.style.width = `${who.w}px` }
    const from = r.large ? Math.min(34, Math.max(25, r.h * 0.22)) : 18
    const strong = element.querySelector<HTMLElement>('strong'), name = fitName(keeper.name, who.w, { from, to: r.large ? 15 : 13 }, (size) => `${r.large ? 700 : 600} ${size}px ${FACE.name}`, measure)
    if (strong !== null) {
      if (!name.clipped) completeNames.add(keeper.name)
      strong.style.fontSize = `${name.size}px`
      put(strong.firstElementChild, name.head)
      if (strong.lastChild !== null && strong.lastChild.textContent !== name.tail) strong.lastChild.textContent = name.tail
    }
    element.classList.toggle('halt', keeper.activity === 'down' || keeper.activity === 'unobserved')
    element.classList.toggle('still', keeper.activity !== 'turning')
    // Work that waits for somebody who does nothing is the last thing to draw faintly.
    element.classList.toggle('rest', (keeper.activity === 'idle' || keeper.activity === 'resting') && !waits(keeper))
    const count = element.querySelector<HTMLElement>('.count')
    if (count !== null) {
      put(count, keeper.backlog === null ? '모름' : keeper.backlog === 0 ? '' : amount(keeper.backlog))
      put(element.querySelector('.what'), keeper.backlog === 0 ? '' : '대기')
      count.classList.toggle('unknown', keeper.backlog === null)
      const most = r.large ? 72 : alone ? Math.max(28, r.h * 0.6) : smallFigure(keeper.backlog ?? 0), wide = measure(count.textContent ?? '', `700 ${most}px ${FACE.number}`)
      count.style.fontSize = keeper.backlog === null ? '' : `${Math.max(14, Math.min(most, most * (number - 2) / Math.max(1, wide)))}px`
    }
  })
  const lefts = keyed<Left>(layer, (l) => `${l.keeper} ${l.tint}`, (l) => {
    const made = el('div', 'left')
    made.style.setProperty('--h', String(tintOf(l.tint).light[2]))
    return made
  }, (l, element) => { if (l.at !== null) at(element, l.at.x, l.at.y) })

  return {
    place(plan, keepers) {
      known = keepers
      alone = standAlone(plan.rows)
      wax = plan.wax
      rows.sync(plan.rows.flatMap((r) => r.keeper === null && r.choir.length === 0 ? [] : [{ ...r, name: r.keeper ?? '' }]))
      lefts.sync(plan.light.left.filter((l) => l.at !== null))
      inside = new Map(plan.light.left.filter((l) => l.at === null).map((l) => [l.keeper, l]))
    },
    tick(unix) {
      lefts.each((left, element) => {
        element.classList.toggle('old', !left.lost && isLate(left, unix))
        element.classList.toggle('lost', left.lost)
        element.classList.toggle('taken', !left.lost && left.taken === true)
        sayLeft(element, left, unix)
      })
      rows.each(({ keeper: name }, element) => {
        const keeper = name === null ? undefined : known.get(name), time = element.querySelector('.time')
        if (keeper === undefined || time === null) return
        const lasts = keeper.activity === 'turning' && keeper.turnStartedAt !== null ? unix - keeper.turnStartedAt : null
        element.classList.toggle('long', lasts !== null && lasts >= LONG_TURN)
        if (lasts === null) put(time, stateOf(keeper))
        else spanInto(time, lasts, '', '')
        beside(element.querySelector('.context'), inside.get(keeper.name), keeper.contextPct, unix)
        const share = lasts === null ? '0' : String(Math.max(2, Math.min(100, Math.round(lasts / FULL_RING * 200) / 2)))
        const gone = element.querySelector('.gone')
        if (gone !== null && gone.getAttribute('data-share') !== share) {
          gone.setAttribute('data-share', share)
          gone.setAttribute('stroke-dasharray', `${share} 200`)
        }
      })
    },
    shine(plan, shine) {
      rows.each((r, element) => {
        element.classList.toggle('off', !(r.keeper === null ? r.choir : [r.keeper]).some(shine.keeper))
        element.classList.toggle('near', shine.near !== null && r.keeper === shine.near)
      })
      lefts.each((l, element) => { element.classList.toggle('off', !plan.light.beams.some((b) => l.flows.includes(b.flow) && b.keepers.includes(l.keeper) && shine.line(b.flow, b.keepers))) })
    },
  }
}
