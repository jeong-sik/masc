/** The words of the look that are no Keeper's: questions, the numbers of the whole, the hours, the flows. */

import { at, el, keyed, put } from '../kit/elements'
import type { Faces } from '../kit/faces'
import type { Lighting } from '../kit/lighting'
import { amount, fitLines, spanOf, sumOf, sumText, type Measure } from '../kit/words'
import { DAY_SLOTS, HALF_HOUR_SEC, type FlowScene, type SceneFlow } from '../scene'
import { heat, shade } from './colours'
import { chipNumber, chipSays, mustSay, type FlowChip, type FlowRow } from './flow-rows'
import type { AskPlace } from './head'
import type { Plan } from './plan'
import { koreanFont, numberFont } from './type'

export interface Labels {
  readonly place: (scene: FlowScene, plan: Plan) => void
  readonly tick: (unix: number) => void
  readonly shine: (shine: Lighting) => void
  readonly past: (scene: FlowScene, plan: Plan, slot: number | null) => void
  /** Words beside a thing or a hand. */
  readonly say: (words: { readonly text: string; readonly x: number; readonly y: number; readonly refused: boolean } | null) => void
}

const twoDigits = (n: number) => String(n).padStart(2, '0')
const clockOf = (unix: number) => { const date = new Date(unix * 1000); return `${twoDigits(date.getHours())}:${twoDigits(date.getMinutes())}` }

/** Where it comes from, when that is not in its name already. */
function sourceOf(flow: SceneFlow): string {
  return [...new Set(flow.lines.map((l) => l.from.title))].filter((title) => !flow.name.includes(title)).join(', ')
}
const flowNumber = (flow: SceneFlow, slot: number | null) => slot === null ? flow.delivered : flow.day?.[slot] ?? null

export function labelsIn(layer: HTMLElement, faces: Faces, measure: Measure): Labels {
  let clock = 0, shownSlot: number | null = null

  const asks = keyed<AskPlace>(layer, (a) => JSON.stringify([a.ask.id, a.ask.keeper, a.folded, a.face]), (a) => {
    const face = el('span', 'pf', faces.make(a.ask.keeper, a.face))
    if (a.folded) return el('article', 'ask folded', face)
    const about = el('div', 'do', el('span', 'pill'), el('span', 'questions'), el('span', 'age'))
    return el('article', 'ask', face, el('div', '', el('span', 'kn', a.ask.keeper), el('p', ''), about))
  }, (a, element) => {
    at(element, a.x, a.y)
    element.style.width = `${a.w}px`
    if (a.folded) return
    put(element.querySelector('.pill'), a.ask.canAnswer ? '답하기' : '읽기')
    put(element.querySelector('.questions'), a.ask.questionCount > 1 ? `질문 ${a.ask.questionCount}개` : '')
    const p = element.querySelector('p')
    put(p, a.lines.join('\n'))
    if (p !== null) p.style.fontSize = `${a.size}px`
  })

  const working = el('div', 'who', el('span', 'num', '', el('small', '')), el('span', 'what'), el('span', 'tick'))
  const disk = el('div', 'disk', el('span', 'num', '', el('small', '', '%')), el('span', '', '디스크'), el('div', 'm', el('span', 'bar'), el('span', 'lit', el('i', '')))), time = el('time', '')
  const numbers = el('aside', '', working, disk, time)
  const day = el('p', 'day', el('span', '', '하루'), el('b', '')), then = el('p', 'then-time'), words = el('div', 'words')
  layer.append(numbers, day, then, words)
  const hours = keyed<{ readonly key: string; readonly x: number; readonly y: number }>(layer, (h) => h.key, (h) => el('span', 'hour', h.key), (h, element) => { at(element, h.x, h.y) })

  const peaks = keyed<{ readonly slot: number; readonly text: string; readonly x: number; readonly y: number }>(layer, (p) => String(p.slot), () => el('span', 'peak'), (p, element) => { at(element, p.x, p.y); put(element, p.text) })

  const setNumber = (row: FlowRow, element: HTMLElement) => {
    const n = flowNumber(row.flow, shownSlot), number = element.querySelector<HTMLElement>('.no'), text = n === null ? '모름' : amount(n)
    if (number === null) return
    // A comma as wide as a digit would tear the number apart.
    if (number.dataset.text !== text) { number.dataset.text = text; number.firstElementChild?.replaceChildren(...text.split(',').flatMap((part, i) => i === 0 ? [part] : [el('i', '', ','), part])) }
    number.classList.toggle('none', n === null)
    number.classList.toggle('nil', n === 0)
    const most = Math.max(15, Math.min(74, row.numberHigh * 0.62)), full = amount(row.flow.delivered ?? 0), digits = full.replaceAll(',', '')
    const wide = measure(digits, numberFont(most, 800)) * 0.96 + (full.length - digits.length) * most * 0.34
    number.style.fontSize = n === null ? '13px' : `${Math.max(12, Math.min(most, most * row.numberWidth / wide))}px`
  }
  const rows = keyed<FlowRow>(layer, (r) => r.flow.id, () => el('article', 'flow', el('div', 'nm', el('b', ''), el('span', '')), el('div', 'no', el('span', ''))), (row, element) => {
    const { flow, h, nameWidth } = row, must = mustSay(flow)
    at(element, row.x, row.y)
    element.style.width = `${row.w}px`
    element.style.height = `${h}px`
    for (const [name, t] of [['--c', 0.78], ['--a', 0.97], ['--b', 0.6]] as const) element.style.setProperty(name, shade(flow.tint, t))
    const size = Math.max(13, Math.min(23, h * 0.24)), fitted = fitLines(flow.name, nameWidth, { from: size, to: h < 34 ? 12 : 12.5 }, h < (must === null ? 33 : 50) ? 1 : 2, (s) => koreanFont(s), measure)
    const name = element.querySelector<HTMLElement>('.nm b'), from = element.querySelector<HTMLElement>('.nm span')
    if (name !== null) { name.style.fontSize = `${fitted.size}px`; put(name, fitted.lines.join('\n')) }
    const height = fitted.lines.length * fitted.size * 1.2
    put(from, must !== null || height + 17 < h ? fitLines(must ?? sourceOf(flow), nameWidth, { from: 12, to: 12 }, 1, (s) => koreanFont(s, 500), measure).lines.join('') : '')
    element.classList.toggle('glows', h > 48)
    element.classList.toggle('closed', !flow.on)
    element.classList.toggle('torn', flow.lost !== null)
    setNumber(row, element)
  })
  const chips = keyed<FlowChip>(layer, (c) => `${c.flow.id} ${c.nameWidth}`, () => el('div', 'chip', el('span', ''), el('b', ''), el('small', '')), (chip, element) => {
    const { flow } = chip
    at(element, chip.x, chip.y)
    element.style.setProperty('--c', shade(flow.tint, 0.78))
    put(element.firstElementChild, chip.nameWidth === 0 ? '' : fitLines(flow.name, chip.nameWidth, { from: 12, to: 12 }, 1, (s) => koreanFont(s, 500), measure).lines.join(''))
    put(element.children[1] ?? null, chip.nameWidth === 0 ? '' : chipNumber(flow))
    put(element.lastElementChild, chip.nameWidth === 0 ? '' : chipSays(flow))
    element.classList.toggle('silent', flow.delivered === 0)
    element.classList.toggle('closed', !flow.on)
    element.classList.toggle('torn', flow.lost !== null)
  })
  const nothing = el('p', 'nothing')
  layer.append(nothing)

  return {
    place(scene, plan) {
      const { head, width, side, column } = plan
      asks.sync(head.asks)
      const total = scene.keepers.length, order = ['turning', 'down', 'idle', 'resting', 'unobserved'], unseen = scene.keepers.filter((k) => k.activity === 'unobserved').length
      numbers.style.right = `${side}px`
      numbers.classList.toggle('small', head.numbers.small)
      const number = working.querySelector('.num'), turning = scene.keepers.filter((k) => k.activity === 'turning').length
      // A stopped Keeper is known to be stopped even when no turn could be read. That nobody works is said only when every turn was read.
      const said = turning > 0 || unseen === 0, count = amount(said ? turning : total)
      working.hidden = total === 0
      put(working.querySelector('.what'), !said ? 'Keeper · 작업 모름' : unseen > 0 ? `일합니다 · ${amount(unseen)}명 모름` : '일합니다')
      if (number?.firstChild?.nodeType === Node.TEXT_NODE) number.firstChild.textContent = count
      else number?.prepend(count)
      put(number?.lastElementChild ?? null, said ? `/${amount(total)}` : '')
      const lamps = working.querySelector<HTMLElement>('.tick'), states = scene.keepers.map((k) => k.activity).sort((a, b) => order.indexOf(a) - order.indexOf(b))
      const lampCount = Math.min(states.length, head.numbers.small ? 50 : 78), marks = Array.from({ length: lampCount }, (_, i) => states[Math.floor(i * states.length / lampCount)] ?? 'idle')
      if (lamps !== null && lamps.dataset.marks !== marks.join()) {
        lamps.dataset.marks = marks.join()
        lamps.replaceChildren(...marks.map((activity) => el('i', activity)))
      }
      disk.hidden = scene.diskPct === null
      if (scene.diskPct !== null) {
        const n = disk.querySelector('.num'), bar = disk.querySelector<HTMLElement>('.m'), lampsN = head.numbers.small ? 18 : 26
        if (n?.firstChild?.nodeType === Node.TEXT_NODE) n.firstChild.textContent = String(scene.diskPct)
        else n?.prepend(String(scene.diskPct))
        disk.style.setProperty('--hot', heat(scene.diskPct / 100))
        bar?.style.setProperty('--n', String(lampsN))
        bar?.style.setProperty('--v', String(Math.round(scene.diskPct / 100 * lampsN)))
      }
      const all = scene.flows === null ? null : sumOf(scene.flows.map(f => f.delivered))
      day.hidden = head.skyline === null
      put(day.lastElementChild, sumText(all))
      at(day, side, head.floor + 4)
      const sky = head.skyline
      hours.sync(sky === null ? [] : Array.from({ length: DAY_SLOTS }, (_, slot) => slot).flatMap((slot) => {
        const date = new Date((scene.dayStartsAt + slot * HALF_HOUR_SEC) * 1000), x = sky.x + slot * sky.pitch
        return date.getMinutes() === 0 && date.getHours() % 3 === 0 && x > side + 110 && x < width - side - 60 ? [{ key: twoDigits(date.getHours()), x: x - 8, y: head.floor + 8 }] : []
      }))
      peaks.sync(sky === null || plan.skyline === null ? [] : plan.skyline.slots.flatMap(({ count, cut }, slot) => cut ? [{
        slot, text: sumText(count), x: sky.x + slot * sky.pitch - 5, y: head.floor - (sky.room[slot] ?? 0) * sky.dot,
      }] : []))
      rows.sync(column.rows)
      chips.sync(column.chips)
      const text = scene.keepers.length === 0 ? 'Keeper가 없습니다' : scene.flows === null ? '흐름을 아직 모릅니다' : scene.flows.length === 0 ? '흐름이 없습니다' : ''
      nothing.hidden = text === ''
      put(nothing, text)
      at(nothing, side, head.asks.length > 0 ? head.floor + 4 : 22)
    },
    tick(unix) {
      clock = unix
      put(time, clockOf(unix))
      asks.each(({ ask }, element) => {
        const age = ask.askedAt === null ? null : spanOf(clock - ask.askedAt)
        put(element.querySelector('.age'), age === null ? '' : `${age.n}${age.unit}째`)
      })
    },
    shine(shine) {
      asks.each((a, element) => { const lit = shine.ask(a.ask); element.classList.toggle('off', !shine.whole && !lit); element.classList.toggle('up', !shine.whole && lit) })
      rows.each((r, element) => { const lit = shine.flow(r.flow.id); element.classList.toggle('off', !lit); element.classList.toggle('up', lit && !shine.whole) })
      chips.each((c, element) => { element.classList.toggle('off', !shine.flow(c.flow.id)) })
    },
    past(scene, plan, slot) {
      shownSlot = slot
      rows.each(setNumber)
      layer.classList.toggle('in-past', slot !== null)
      then.hidden = slot === null || plan.head.skyline === null
      if (slot === null || plan.head.skyline === null) { hours.each((_, element) => { element.classList.remove('off') }); return }
      const from = scene.dayStartsAt + slot * HALF_HOUR_SEC
      then.replaceChildren(`${clockOf(from)}–${clockOf(from + HALF_HOUR_SEC)} `, el('b', '', sumText(plan.skyline?.slots[slot]?.count ?? null)))
      const wide = 150, x = plan.head.skyline.x + (slot + 0.5) * plan.head.skyline.pitch - wide / 2
      const left = Math.max(plan.side, Math.min(plan.width - plan.side - wide, x))
      at(then, left, plan.head.floor + 3)
      hours.each((hour, element) => { element.classList.toggle('off', hour.x > left - 18 && hour.x < left + wide) })
    },
    say(said) {
      words.hidden = said === null
      if (said === null) return
      put(words, said.text)
      words.classList.toggle('refused', said.refused)
      at(words, said.x, said.y)
    },
  }
}
