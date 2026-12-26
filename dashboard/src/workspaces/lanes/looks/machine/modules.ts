/** The modules of the rack as they are seen: a meter of the day, a number, a switch and a jack. */

import { el, keyed, put } from '../kit/elements'
import type { Faces } from '../kit/faces'
import type { Lighting } from '../kit/lighting'
import { amount, fitLines, spanOf, type Measure } from '../kit/words'
import { DAY_SLOTS, type DayCounts, type SceneFlow } from '../scene'
import type { Module, ModuleSize, Rack } from './rack'
import { UNLIT, hueOf, type Hue } from './tints'
import { clamp, figureFont, flowFont, keeperFont, textFont } from './type'

interface Look { readonly name: number; readonly figure: number; readonly head: number }
const LOOKS: Readonly<Record<ModuleSize, Look>> = {
  xl: { name: 25, figure: 0.56, head: 13 }, l: { name: 19, figure: 0.56, head: 10 }, m: { name: 17, figure: 0.54, head: 9 }, s: { name: 16, figure: 0.5, head: 8 },
  half: { name: 14, figure: 0.55, head: 5 }, plate: { name: 13, figure: 0.55, head: 0 },
}

/** Room beside the lever of the largest module: for '대기 88건 88시간째', and for how many alone. */
const OWED_WHOLE = 112
const OWED_SHORT = 66

const UNKNOWN = '모름'

/** What a module has to say beside its lever, the longest words first: what was lost, what waits, that it is off. */
function saysOf(flow: SceneFlow, now: number): readonly string[] {
  const ago = (at: number) => { const { n, unit } = spanOf(now - at); return `${n}${unit}` }
  if (flow.lost !== null) return [`${ago(flow.lost.at)} 전 못 받음`, '못 받음']
  const { waiting } = flow
  if (waiting === null || waiting.count === 0) return flow.on ? [] : ['꺼짐']
  // Rows of a Keeper that works on some of them are not left lying: only the others have an age.
  const left = flow.receivers.filter((r) => (r.waiting?.count ?? 0) > 0 && (r.waiting?.takenBy?.length ?? 0) === 0), taken = (waiting.takenBy?.length ?? 0) > 0
  if (taken && left.length === 0) return [`${amount(waiting.count)}건 작업 중`, '작업 중']
  const count = taken ? left.reduce((all, r) => all + (r.waiting?.count ?? 0), 0) : waiting.count, oldestAt = taken ? Math.min(...left.map((r) => r.waiting?.oldestAt ?? Infinity)) : waiting.oldestAt ?? Infinity
  const short = `대기 ${amount(count)}건`
  return oldestAt === Infinity ? [short] : [`${short} ${ago(oldestAt)}째`, short]
}

/** Half hours are drawn two and two where one of them would be much narrower than high. */
const paired = (w: number, step: number): boolean => w / DAY_SLOTS < 2.6 || (w / DAY_SLOTS < 4.4 && step >= 4.5)
const byHour = (day: DayCounts | null): DayCounts | null => day?.flatMap((n, i) => { const next = day[i + 1] ?? null; return i % 2 === 1 ? [] : [n === null && next === null ? null : (n ?? 0) + (next ?? 0)] }) ?? null

/** Holes of a loudspeaker, one column for each half hour. Lit holes take the colour of the flow, and the top another. */
function drawMeter(canvas: HTMLCanvasElement, slots: DayCounts | null, hue: Hue, dark: boolean, w: number, h: number, rows: number, dpr: number): void {
  const c = canvas.getContext('2d')
  if (c === null) return
  canvas.width = Math.round(w * dpr)
  canvas.height = Math.round(h * dpr)
  c.setTransform(dpr, 0, 0, dpr, 0, 0)
  // A day that is not known has no holes: a day without any delivery has only holes.
  if (slots === null) return
  const step = h / rows, two = paired(w, step), day = two ? byHour(slots) : slots, columns = two ? DAY_SLOTS / 2 : DAY_SLOTS
  const pitch = w / columns, r = Math.min(pitch, step) * 0.385, most = Math.max(1, ...(day ?? []).map((n) => n ?? 0))
  const paint = c.createLinearGradient(0, h, 0, 0)
  paint.addColorStop(0, dark ? hue.main : hue.deep); paint.addColorStop(0.42, hue.main); paint.addColorStop(0.62, hue.main); paint.addColorStop(1, hue.top)
  const holes = new Path2D(), lights: { path: Path2D; strength: number }[] = []
  for (let i = 0; i < columns; i++) {
    const n = day?.[i] ?? null, high = (n ?? 0) / most * rows
    if (n === null) continue
    for (let j = 0; j < rows; j++) {
      const x = (i + 0.5) * pitch, y = h - (j + 0.5) * step, on = clamp(0, n > 0 && j === 0 ? Math.max(high, 0.75) : high - j, 1), path = on > 0.04 ? new Path2D() : holes
      path.moveTo(x + r, y)
      path.arc(x, y, r, 0, 7)
      if (path !== holes) lights.push({ path, strength: Math.max(0.4, on) })
    }
  }
  c.fillStyle = dark ? 'rgb(255 240 210 / .13)' : 'rgb(88 70 40 / .2)'
  c.fill(holes)
  c.fillStyle = paint
  for (const { path, strength } of lights) { c.globalAlpha = strength; c.fill(path) }
  c.globalAlpha = 1
}

export interface Modules {
  readonly place: (rack: Rack, unix: number, dpr: number) => void
  readonly shine: (light: Lighting) => void
}

export function modulesIn(layer: HTMLElement, faces: Faces, measure: Measure): Modules {
  let dpr = 1, clock = 0
  const speaker = el('div', 'speaker')
  layer.append(speaker)

  const plates = keyed<Module>(layer, ({ flow }) => flow.id, () => el('div', 'mod'), (module, plate) => {
    const { flow, size, x, y, w, h, jack, lever } = module, hue = flow.on ? hueOf(flow.tint) : UNLIT, others = flow.owner === 'other'
    const figure = figureOf(flow, size)
    const made = JSON.stringify([size, w, h, flow.name, flow.on, flow.tint, flow.canChange, others, flow.lost === null, size === 'plate' ? figure : figure.length, dpr, flow.lines[0]?.from.title])
    if (plate.dataset.made !== made) {
      plate.dataset.made = made
      plate.className = ['mod', size, flow.on ? '' : 'dead', others ? 'others' : '', flow.canChange ? '' : 'locked', flow.lost === null ? '' : 'torn'].join(' ')
      plate.style.cssText = `left:${x}px;top:${y}px;width:${w}px;height:${h}px;--deep:${others ? hue.light : hue.deep};--main:${hue.main};--light:${hue.light}`
      plate.replaceChildren(...partsOf(module))
      const toggle = plate.querySelector<HTMLElement>('.switch'), hole = plate.querySelector<HTMLElement>('.jack')
      if (toggle !== null) toggle.style.cssText = `left:${lever.x - x}px;top:${lever.y - y}px;width:${lever.w}px;height:${lever.h}px`
      if (hole !== null) hole.style.cssText = `left:${jack.x - jack.r - x}px;top:${jack.y - jack.r - y}px;width:${jack.r * 2}px;height:${jack.r * 2}px`
    } else if (plate.style.top !== `${y}px` || plate.style.left !== `${x}px`) { plate.style.left = `${x}px`; plate.style.top = `${y}px` }
    if (size !== 'plate') put(plate.querySelector('.number'), figure)
    const meter = plate.querySelector('canvas'), said = JSON.stringify(flow.day)
    if (meter !== null && meter.dataset.said !== said) {
      meter.dataset.said = said
      drawMeter(meter, flow.day, hue, others, Number(meter.dataset.w), Number(meter.dataset.h), Number(meter.dataset.rows), dpr)
    }
    const owed = plate.querySelector<HTMLElement>('.owed')
    if (owed !== null) put(owed, saysOf(flow, clock).find((words) => measure(words, textFont(13)) <= Number(owed.dataset.room)) ?? '')
  })

  function partsOf(module: Module): readonly HTMLElement[] {
    const { flow, size, w, h, jack, lever, x } = module, look = LOOKS[size], tools = [el('i', 'switch'), el('i', 'jack')], text = figureOf(flow, size)
    const name = el('span', 'name'), number = el('span', text === UNKNOWN ? 'number unknown' : 'number', text)
    if (size === 'plate') {
      // A five-column rack has little space between the switch and socket.
      // Use the real edges of both controls. Never crop a number to a prefix.
      const left = lever.x + lever.w + 3, right = jack.x - jack.r - 2, room = right - left
      const fonts = text === UNKNOWN ? [textFont(12.5)] : [figureFont(15), keeperFont(14), keeperFont(12)]
      const plain = flow.delivered === null || text === '' ? text : String(flow.delivered)
      const fittedNumber = [text, plain].flatMap(content => fonts.map(font => ({ content, font })))
        .find(({ content, font }) => measure(content, font) <= room)
      const wide = fittedNumber === undefined ? 0 : measure(fittedNumber.content, fittedNumber.font)
      if (fittedNumber === undefined) number.hidden = true
      else {
        number.textContent = fittedNumber.content
        number.style.font = fittedNumber.font
        number.style.right = `${x + w - right}px`
      }
      const free = room - (wide > 0 ? wide + 3 : 0)
      if (free >= measure('…', textFont(12))) {
        const fitted = fitLines(flow.name, free, { from: look.name, to: 12 }, 1, textFont, measure)
        name.textContent = fitted.lines[0] ?? ''
        name.style.left = `${left - x}px`
        name.style.fontSize = `${fitted.size}px`
      }
      return [name, number, ...tools]
    }
    const [from] = flow.lines.map((l) => l.from), senders = from?.keepers ?? []
    if (size === 'half') {
      const figure = text === UNKNOWN ? 13 : clamp(18, h * look.figure, 26), wide = measure(text, text === UNKNOWN ? textFont(figure) : figureFont(figure)) + 8, left = 7, face = senders[0] === undefined ? null : faces.make(senders[0], 25), start = left + (face === null ? 2 : 30)
      const room = lever.x - x - start - wide - 6, fitted = fitLines(flow.name, room, { from: look.name, to: 12 }, 1, flowFont, measure)
      name.textContent = fitted.lines[0] ?? ''
      name.style.cssText = `left:${start}px;top:${h * 0.14}px;font-size:${fitted.size}px`
      number.style.cssText = `right:${w - (lever.x - x) + 7}px;top:${h * 0.16}px;font-size:${figure}px`
      if (face !== null) { face.classList.add('from'); face.style.cssText += `;left:${left}px;top:${(h - 25) / 2}px` }
      const under = Math.max(60, lever.x - x - start - 8), owed = el('span', 'owed')
      owed.dataset.room = String(under)
      owed.style.cssText = `left:${start}px;top:${h * 0.52}px`
      return [...face === null ? [] : [face], name, number, flow.lost === null ? meterOf(start, h * 0.6, under, h * 0.27, 3) : owed, ...tools]
    }
    const high = clamp(20, Math.min(h * look.figure, (lever.y - module.y - look.head - 5) / 0.92), 104), figure = text === UNKNOWN ? 17 : Math.min(high, high * w * 0.42 / Math.max(1, measure(text, figureFont(high)))), wide = measure(text, text === UNKNOWN ? textFont(figure) : figureFont(figure)), left = 14, room = w - left - wide - (size === 'xl' ? 34 : 62)
    const faceSize = size === 'xl' ? 30 : 23, shown = senders.slice(0, 2), titled = shown.length === 0 && from !== undefined && from.title !== flow.name, space = shown.length > 0 ? faceSize * (shown.length === 2 ? 1.6 : 1) + 8 : 0
    const fitted = fitLines(flow.name, room - space, { from: look.name, to: 13 }, 1, flowFont, measure), wideName = measure(fitted.lines[0] ?? '', flowFont(fitted.size))
    const head = el('header', '')
    head.style.cssText = `left:${left}px;top:${look.head}px;width:${room}px;height:${size === 'xl' ? 32 : 24}px`
    name.textContent = fitted.lines[0] ?? ''
    name.style.fontSize = `${fitted.size}px`
    head.append(...shown.map((keeper) => faces.make(keeper, faceSize)), name)
    if (titled && from !== undefined) {
      const free = room - wideName - 10, small = size === 'xl' ? 15 : 13
      if (free > 34) { const words = fitLines(from.title, free, { from: small, to: 12 }, 1, textFont, measure), said = el('small', '', words.lines[0] ?? ''); said.style.fontSize = `${words.size}px`; head.append(said) }
    }
    number.style.cssText = `right:${size === 'xl' ? 14 : w - (jack.x - jack.r - x) + 7}px;top:${look.head + 2}px;font-size:${figure}px`
    const top = look.head + (size === 'xl' ? 38 : 28), under = size === 'xl' ? lever.x - x - left - 18 - Math.max(wide - (w - 14 - (lever.x - x)), w > 440 ? OWED_WHOLE : OWED_SHORT) : w * 0.58
    const owed = el('span', 'owed')
    owed.dataset.room = String(lever.x - x - 10 - left - under - 8)
    owed.style.cssText = `right:${w - (lever.x - x) + 10}px;top:${jack.y - module.y - 9}px`
    const available = h - top - 10
    const rows = Math.max(3, Math.round(available / clamp(5, under / DAY_SLOTS * (paired(under, 5) ? 2 : 1), 7)))
    const meter = under > 0 && available > 0 ? [meterOf(left, top, under, available, rows)] : []
    return [head, number, ...meter, owed, ...tools]
  }

  function meterOf(x: number, y: number, w: number, h: number, rows: number): HTMLElement {
    const canvas = document.createElement('canvas')
    canvas.className = 'meter'
    canvas.style.cssText = `left:${x}px;top:${y}px;width:${w}px;height:${h}px`
    Object.assign(canvas.dataset, { w: String(w), h: String(h), rows: String(rows) })
    return canvas
  }

  return {
    place(rack, unix, ratio) {
      dpr = Math.min(2, ratio)
      clock = unix
      plates.sync(rack.modules)
      speaker.hidden = rack.speaker === null
      if (rack.speaker !== null) speaker.style.cssText = `left:${rack.speaker.x}px;top:${rack.speaker.y}px;width:${rack.speaker.w}px;height:${rack.speaker.h}px`
    },
    shine(light) {
      plates.each(({ flow }, plate) => { plate.classList.toggle('dim', !light.flow(flow.id)) })
    },
  }
}

function figureOf(flow: SceneFlow, size: ModuleSize): string {
  if (flow.delivered === null) return UNKNOWN
  return size === 'plate' && flow.delivered === 0 ? '' : amount(flow.delivered)
}
