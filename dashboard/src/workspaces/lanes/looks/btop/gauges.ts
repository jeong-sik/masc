/** The Keepers on the wall: a face in the light of its flame, and what it carries as numbers over rows of lamps. */

import { at, el, keyed, put } from '../kit/elements'
import type { Faces } from '../kit/faces'
import type { Lighting } from '../kit/lighting'
import { amount, fitName, spanOf, type Measure } from '../kit/words'
import type { LanesScene, SceneKeeper } from '../scene'
import { heat, shade } from './colours'
import { upperOf } from './panels'
import type { Plan, Seat } from './plan'
import type { Reach } from './reach'
import { koreanFont, numberFont } from './type'

/** A turn this long fills its lamps. */
const FULL_TURN = 2400
/** Waiting work that lights two thirds of the lamps. More of it goes on to light them, ever slower. */
const HEAVY = 13.5
export const loadShare = (backlog: number): number => 1 - Math.exp(-backlog / HEAVY)

const LAMP = 4
const BIG_LAMP = 5

interface Brought { readonly n: number; readonly shared: number; readonly tint: number }

/** `share` is null for a number that is no burden: the turns of somebody who rests. */
type Burden = { readonly text: string; readonly unit: string; readonly share: number | null } | null

/** How much there is room to say of what waits. */
type Says = 'all' | 'count' | 'nothing'

export interface Gauges {
  readonly place: (scene: LanesScene, plan: Plan) => void
  readonly tick: (unix: number) => void
  readonly shine: (shine: Lighting) => void
  /** Shows what a half hour of the day brought instead of the whole day. */
  readonly past: (slot: number | null) => void
}

function stateOf(keeper: SceneKeeper): string {
  switch (keeper.activity) {
    case 'turning': return '작업 중'
    case 'down': return '멈춤'
    case 'unobserved': return '모름'
    case 'idle':
    case 'resting': return '쉼'
  }
}

const colour = (element: HTMLElement, name: string, value: string) => { if (element.style.getPropertyValue(name) !== value) element.style.setProperty(name, value) }

/** A number, small lamps under it. The hotter, the larger the number. */
function meter(): HTMLElement { return el('div', 'm', el('b', '', '', el('u', '')), el('span', 'bar'), el('span', 'lit', el('i', ''))) }

function setMeter(m: Element | null | undefined, share: number | null, text: string, unit: string, from: number, to: number): void {
  if (!(m instanceof HTMLElement)) return
  const lamps = Number(m.style.getPropertyValue('--n')), lit = share === null || share <= 0 ? 0 : Math.max(1, Math.round(Math.min(1, share) * lamps))
  colour(m, '--v', String(lit))
  colour(m, '--hot', heat(share ?? 0))
  const words = m.firstElementChild
  if (!(words instanceof HTMLElement)) return
  colour(words, 'color', share === null ? 'var(--dim)' : heat(share, true))
  colour(words, 'font-size', `${Math.round(from + (to - from) * Math.min(1, Math.max(0, ((share ?? 0) - 0.55) / 0.35)))}px`)
  if (words.firstChild?.nodeType === Node.TEXT_NODE) { if (words.firstChild.textContent !== text) words.firstChild.textContent = text } else words.prepend(text)
  put(words.lastElementChild, unit)
}

export function gaugesIn(layer: HTMLElement, faces: Faces, measure: Measure): Gauges {
  let known: ReadonlyMap<string, SceneKeeper> = new Map(), reach: ReadonlyMap<string, readonly Reach[]> = new Map(), shownSlot: number | null = null, clock = 0

  const nameOf = () => el('span', 'kn', el('s', ''), '')
  const setName = (element: Element | null, name: string, room: number, from: number) => {
    if (!(element instanceof HTMLElement)) return
    const fitted = fitName(name, room, { from, to: 12 }, (size) => numberFont(size, 500), measure)
    element.style.fontSize = `${fitted.size}px`
    put(element.firstElementChild, fitted.head)
    if (element.lastChild !== null && element.lastChild.textContent !== fitted.tail) element.lastChild.textContent = fitted.tail
  }

  /** What each flow brought here. A flow that leads to one Keeper only says so itself. */
  const broughtBy = (keeper: string, most: number, always: boolean): readonly Brought[] => (reach.get(keeper) ?? []).flatMap(({ flow, count, day, shared }) => {
      const n = shownSlot === null ? count : day?.[shownSlot] ?? null
      return n === null || n === 0 || (!always && flow.receivers.filter((r) => r.delivered !== 0).length < 2) ? [] : [{ n, shared, tint: flow.tint }]
    }).slice(0, most)
  const widthOf = (parts: readonly Brought[]) => parts.reduce((sum, { n, shared }) => sum + 8 + measure(amount(n), numberFont(15)) + (shared > 1 ? measure(`${shared}명이`, koreanFont(12)) + 3 : 0), 0)
  const broughtWidth = (keeper: string, most: number) => widthOf(broughtBy(keeper, most, false))
  const setBrought = (element: Element | null, parts: readonly Brought[]) => {
    if (element === null) return
    const text = JSON.stringify(parts)
    if (element.getAttribute('data-parts') === text) return
    element.setAttribute('data-parts', text)
    element.replaceChildren(...parts.map(({ n, shared, tint }) => { const made = el('span', 'in', ...(shared > 1 ? [el('small', '', `${shared}명이`)] : []), amount(n)); made.style.color = shade(tint, 0.82); return made }))
  }

  /** What a flow left before this Keeper, and for how long. Its age says nothing any more once the running turn has taken some of it. */
  const waitingOf = (keeper: string) => {
    const first = (reach.get(keeper) ?? []).find(({ waiting }) => waiting !== null && waiting.count > 0), waiting = first?.waiting ?? null
    if (first === undefined || waiting === null) return null
    const age = waiting.oldestAt === null ? null : spanOf(clock - waiting.oldestAt), taken = waiting.takenBy?.includes(keeper) ?? false
    return { tint: first.flow.tint, count: amount(waiting.count), then: taken ? { n: '', unit: '작업 중' } : age === null ? null : { n: String(age.n), unit: `${age.unit}째` } }
  }
  const setWaiting = (element: Element | null, keeper: string, says: Says) => {
    const first = says === 'nothing' ? null : waitingOf(keeper), then = says === 'all' ? first?.then ?? null : null, text = JSON.stringify([first, then])
    if (element === null || element.getAttribute('data-says') === text) return
    element.setAttribute('data-says', text)
    if (first === null) { element.replaceChildren(); return }
    const made = el('span', 'left', el('span', '', first.count, el('u', '', '건')), ...(then === null ? [] : [' ', el('span', '', then.n, el('u', '', then.unit))]))
    made.style.color = shade(first.tint, 0.82)
    element.replaceChildren(made)
  }
  /** On one line, or with its age under it. */
  const waitingWidth = (keeper: string, size: number, lines: 1 | 2, says: Says = 'all') => {
    const first = waitingOf(keeper)
    if (first === null || says === 'nothing') return 0
    const count = measure(`${first.count}건`, numberFont(size)), then = first.then === null || says === 'count' ? 0 : measure(first.then.n, numberFont(size)) + measure(first.then.unit, koreanFont(13))
    return (lines === 1 ? count + then + (then > 0 ? 8 : 0) : Math.max(count, then)) + 8
  }
  const saysOf = new Map<string, Says>()

  const make = (seat: Seat): HTMLElement => {
    const face = el('span', 'pf', faces.make(seat.keeper, Math.round(seat.face.r * 2)))
    switch (seat.kind) {
      case 'panel': return el('article', 'k big panel', face, el('div', 'on', el('div', 'top', nameOf(), el('span', 'ins')), el('div', 'q', el('b', ''), el('u', '', '건'), el('span', 'lefts')), el('div', 'm mq', el('span', 'bar'), el('span', 'lit', el('i', ''))), el('div', 'trio', meter(), meter(), el('div', 'own-day', el('b', ''), el('u', '', '턴'))), el('p', 'tail')))
      case 'big': return el('article', 'k big', face, el('div', 'on', el('div', 'top', nameOf(), el('span', 'ins')), el('div', 'q', el('b', ''), el('u', '', '건'), el('span', 'lefts')), el('div', 'm mq', el('span', 'bar'), el('span', 'lit', el('i', ''))), el('div', 'trio', meter(), meter())))
      case 'cell': return el('article', 'k cell', face, el('div', 'on', el('div', 'top', nameOf(), el('span', 'ins'), el('span', 'lefts')), el('div', 'trio', meter(), meter(), meter())))
      case 'rest': return el('article', 'k rest', face, el('span', 'ns', el('span', 'ins'), el('span', 'own')), nameOf())
      case 'bed': return el('article', seat.named ? 'k bed named' : 'k bed', face, ...(seat.named ? [nameOf()] : []))
    }
  }

  const setNumbers = (seat: Seat, element: HTMLElement, keeper: SceneKeeper) => {
    const { kind } = seat, works = keeper.activity === 'turning', { backlog, contextPct: context, turnStartedAt } = keeper
    if (kind === 'rest') {
      const own = element.querySelector('.own')
      if (own === null) return
      // One that began to work when the gauges were full works here until the wall is laid out anew.
      const { n, unit } = spanOf(clock - (turnStartedAt ?? clock)), down = keeper.activity === 'down', state = down ? '멈춤' : works ? turnStartedAt === null ? stateOf(keeper) : `${n}${unit}` : ''
      put(own, [backlog !== null && backlog > 0 ? `${amount(backlog)}건` : '', state].filter((part) => part !== '').join(' '))
      own.classList.toggle('stop', down)
      return
    }
    if (kind === 'bed') return
    const lasts = works && turnStartedAt !== null ? clock - turnStartedAt : null, span = lasts === null ? null : spanOf(lasts)
    const tight = seat.h < 44, [low, high] = kind !== 'cell' ? [15, seat.h < 128 ? 19 : 24] : tight ? [13, seat.h < 40 ? 14 : 16] : seat.h < 53 ? [14, 17] : [15, 23]
    const [a, b, c] = element.querySelectorAll('.trio .m'), large = kind !== 'cell', [turn, full] = large ? [a, b] : [b, c]
    if (large && works && backlog === 0) setMeter(turn, 0, '0', '건', low, high)
    else setMeter(turn, lasts === null ? null : Math.max(0.02, lasts / FULL_TURN), span === null ? stateOf(keeper) : String(span.n), span?.unit ?? '', low, high)
    setMeter(full, context === null ? null : context / 100, context === null ? '?' : String(context), '%', low, high)
    if (kind === 'cell') setMeter(a, backlog === null ? null : loadShare(backlog), backlog === null ? '?' : amount(backlog), '건', low, high)
  }

  /** The one number of a big Keeper: the work that waits for it, or, when none does, how long its turn runs. */
  const burdenOf = ({ backlog, turnStartedAt, activity, turns }: SceneKeeper): Burden => {
    if (activity !== 'turning' && (backlog ?? 0) === 0) {
      const known = turns?.filter((n) => n !== null) ?? []
      return known.length === 0 ? null : { text: amount(known.reduce((a, b) => a + b, 0)), unit: '턴', share: null }
    }
    if (turnStartedAt !== null && backlog === 0) { const { n, unit } = spanOf(clock - turnStartedAt); return { text: String(n), unit, share: (clock - turnStartedAt) / FULL_TURN } }
    return backlog === null ? { text: '?', unit: '건', share: 0 } : { text: amount(backlog), unit: '건', share: loadShare(backlog) }
  }

  const setPlace = (seat: Seat, element: HTMLElement) => {
    const keeper = known.get(seat.keeper), { kind, w, h, face: { r } } = seat
    if (keeper === undefined) return
    at(element, seat.x, seat.y)
    element.style.width = `${w}px`
    element.style.height = `${h}px`
    const first = (reach.get(seat.keeper) ?? []).find((one) => !one.silent)
    const burden = burdenOf(keeper)
    colour(element, '--halo', kind === 'big' || (kind === 'panel' && typeof burden?.share === 'number') ? heat(burden?.share ?? 0) : first === undefined || kind === 'bed' ? 'transparent' : shade(first.flow.tint, 0.62))
    element.classList.toggle('works', keeper.activity === 'turning')
    element.classList.toggle('halt', keeper.activity === 'down' || keeper.activity === 'unobserved')
    if (kind === 'big' || kind === 'panel') {
      const high = kind === 'panel' ? upperOf(seat) : h, room = w - r * 2 - (kind === 'panel' ? 18 : 14), lamps = Math.max(8, Math.floor(room / BIG_LAMP)), small = Math.max(5, Math.floor((room - (kind === 'panel' ? 76 : 10)) / 2 / LAMP))
      const wide = waitingWidth(seat.keeper, 17, 2), { text, unit, share } = burden ?? { text: stateOf(keeper), unit: '', share: null }, hot = share ?? 0, best = Math.min(high * (high < 114 ? 0.36 : high < 128 ? 0.4 : high < 200 ? 0.46 : 0.36), 104) * (share === null ? 0.72 : 1)
      const size = Math.max(24, Math.min(best, best * (room - 20 - wide) / measure(text, numberFont(best, 800)))), number = element.querySelector<HTMLElement>('.q b')
      element.style.setProperty('--room', `${room}px`)
      element.style.columnGap = '14px'
      setName(element.querySelector('.kn'), seat.keeper, room - broughtWidth(seat.keeper, 2), Math.max(15, Math.min(20, high * 0.112)))
      put(number, text)
      put(element.querySelector('.q > u'), unit)
      if (number !== null) number.style.fontSize = `${size}px`
      colour(element, '--hot', share === null ? '#a3988b' : heat(hot)); colour(element, '--a', share === null ? '#e8dfd1' : heat(Math.max(0.42, hot * 0.5)))
      element.classList.toggle('calm', share === null)
      const [queue, turn, full] = element.querySelectorAll<HTMLElement>('.m')
      queue?.style.setProperty('--n', String(lamps))
      queue?.style.setProperty('--v', String(hot === 0 ? 0 : Math.max(1, Math.round(Math.min(1, hot) * lamps))))
      for (const m of [turn, full]) m?.style.setProperty('--n', String(small))
      saysOf.set(seat.keeper, 'all')
      setWaiting(element.querySelector('.lefts'), seat.keeper, 'all')
      if (kind === 'panel') {
        element.style.gridTemplateRows = `${high}px`
        const turns = keeper.turns?.filter((n) => n !== null) ?? []
        element.querySelector('.own-day')?.toggleAttribute('hidden', share === null || turns.length === 0)
        put(element.querySelector('.own-day b'), amount(turns.reduce((a, b) => a + b, 0)))
        element.classList.toggle('short', high < 220)
        put(element.querySelector('.tail'), high < 176 ? '' : (keeper.tail ?? keeper.doing ?? '').replaceAll(/\s+/g, ' ').trim())
      }
    } else if (kind === 'cell') {
      const room = w - r * 2 - 10, lamps = Math.max(4, Math.floor((room - 16) / 3 / LAMP)), letter = h < 44 ? 12 : 13
      // The name comes first, then what waits, then what came.
      const wide = measure(seat.keeper, numberFont(letter, 500)), brought = broughtWidth(seat.keeper, 2)
      const says = (['all', 'count'] as const).find((much) => { const waits = waitingWidth(seat.keeper, 14, 1, much); return waits > 0 && wide + waits <= room }) ?? 'nothing', waits = waitingWidth(seat.keeper, 14, 1, says)
      const saysBrought = wide + brought + waits <= room
      saysOf.set(seat.keeper, says)
      element.style.setProperty('--room', `${room}px`)
      element.classList.toggle('tight', h < 44)
      element.classList.toggle('mini', h < 34)
      setName(element.querySelector('.kn'), seat.keeper, room - waits - (saysBrought ? brought : 0), letter)
      element.classList.toggle('brief', !saysBrought)
      for (const m of element.querySelectorAll<HTMLElement>('.m')) m.style.setProperty('--n', String(lamps))
      setWaiting(element.querySelector('.lefts'), seat.keeper, says)
    } else if (kind === 'rest') setName(element.querySelector('.kn'), seat.keeper, w - 10, 12)
    else if (seat.named) setName(element.querySelector('.kn'), seat.keeper, w - 8, 12)
    setNumbers(seat, element, keeper)
  }
  const setIns = (seat: Seat, element: HTMLElement) => {
    let parts = broughtBy(seat.keeper, 2, seat.kind === 'rest' || shownSlot !== null)
    // Beside a resting face there is only the width of its place, and what waits comes first.
    const own = seat.kind === 'rest' ? measure(element.querySelector('.own')?.textContent ?? '', numberFont(13)) + 8 : 0
    if (seat.kind === 'rest') while (parts.length > 0 && widthOf(parts) + own > seat.w + 4) parts = parts.slice(0, -1)
    setBrought(element.querySelector('.ins'), parts)
  }

  const seats = keyed<Seat>(layer, (s) => `${s.kind} ${s.named ? 'n' : ''} ${Math.round(s.face.r)} ${s.keeper}`, make, (seat, element) => { setPlace(seat, element); setIns(seat, element) })
  return {
    place(scene, plan) {
      known = new Map(scene.keepers.map((k) => [k.name, k]))
      reach = plan.reach
      seats.sync(plan.seats)
      layer.classList.toggle('unsaid', !plan.seats.some((s) => s.kind === 'rest' && ((reach.get(s.keeper) ?? []).some((r) => !r.silent && r.count !== null) || (known.get(s.keeper)?.backlog ?? 0) > 0)))
    },
    tick(unix) {
      clock = unix
      seats.each((seat, element) => {
        const keeper = known.get(seat.keeper)
        if (keeper === undefined) return
        setNumbers(seat, element, keeper)
        setWaiting(element.querySelector('.lefts'), seat.keeper, saysOf.get(seat.keeper) ?? 'nothing')
      })
    },
    shine(shine) {
      let many = -1
      if (!shine.whole) seats.each(({ keeper }) => { if (shine.keeper(keeper)) many++ })
      seats.each((seat, element) => {
        const lit = shine.keeper(seat.keeper)
        element.classList.toggle('off', !lit)
        element.classList.toggle('up', lit && !shine.whole)
        element.classList.toggle('near', shine.near === seat.keeper)
        element.classList.toggle('lone', shine.near === seat.keeper || (lit && many === 0))
      })
    },
    past(slot) {
      shownSlot = slot
      seats.each((seat, element) => {
        const turns = slot === null ? null : known.get(seat.keeper)?.turns?.[slot] ?? null, brought = slot === null ? 0 : (reach.get(seat.keeper) ?? []).reduce((sum, r) => sum + (r.day?.[slot] ?? 0), 0)
        element.classList.toggle('past', slot !== null)
        element.classList.toggle('then', slot !== null && ((turns ?? 0) > 0 || brought > 0))
        setIns(seat, element)
      })
    },
  }
}
