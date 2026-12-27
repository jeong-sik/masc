// Brings the cells of a sheet of parts into their states and to their places,
// and looks at it. Every state there is a true one, brought about as a hand would.
import { hash } from '../built.ts'
import { type Able, HELD, readAble, waitedOn } from '../eyes/able.ts'
import type { Check, Measured } from '../eyes/checks.ts'
import { holding } from '../eyes/hold.ts'
import type { Drawing, Frame, Region, Seen } from '../eyes/look.ts'
import { type Noticed, noticed } from '../eyes/noticed.ts'
import type { Pixels } from '../eyes/png.ts'
import { prints } from '../eyes/prints.ts'
import { MARK, OURS } from '../expand.ts'
import type { State } from '../protocol.ts'
import type { Spot } from '../remember.ts'
import { ONE_BY_ONE } from '../states.ts'
import { count, findHung, isListOpen, label, leave, listsIn, movingIn, opensElsewhere, paintApart, place, reachesAt, selectorsIn } from './cells.ts'
import { COLUMN, layOut, type Place, type Seat, WIDTHS } from './layout.ts'
import { CELL } from './rows.ts'
import { atRest, type Kit, markOf, stateAt } from './sheet.ts'

type Said = Pick<Able, 'typed' | 'hand' | 'bubble'>
/** A kind of a part in a state. */
export interface Tried {
  readonly row: number
  readonly state: State
  readonly able: Said
  /** What is seen of the state, or that something begins to move there, which no picture shows. Nothing is known where the picture ends above it. */
  readonly noticed: Noticed | 'moves' | undefined
}
/** What came of the parts. */
export interface Came {
  readonly tried: readonly Tried[]
  /** The rows in which something can be pressed, chosen or typed into. */
  readonly live: ReadonlySet<number>
  /** Those with a select whose list is not open here, and whether the page could draw it. */
  readonly shut: readonly { readonly row: number; readonly isDrawn: boolean }[]
  /** Those in which something opens that stands by the window. */
  readonly hung: readonly number[]
  /** Its cells, by their marks. */
  readonly spots: Readonly<Record<string, Spot>>
}

const NTH = `${OURS}nth`, HUNG = `${OURS}hung`, APART = `${OURS}apart`
/** What opens can hold the only field of a part, so it is asked after that what can be disabled. */
const IN_TURN: readonly State[] = ['hover', 'focus', 'pressed', 'open', 'checked', 'disabled', 'wrong']
/** Of these one element in a cell is so at a time. */
const ONCE: ReadonlySet<State> = new Set<State>([...ONE_BY_ONE, 'open'])
const NAMES: Readonly<Record<Seat, { readonly ko: string; readonly en: string }>> = {
  rest: { ko: '평소', en: 'at rest' }, hover: { ko: '마우스 올림', en: 'hover' }, focus: { ko: '포커스', en: 'focus' }, pressed: { ko: '누름', en: 'pressed' },
  open: { ko: '펼침', en: 'open' }, checked: { ko: '고름', en: 'checked' }, disabled: { ko: '못 씀', en: 'disabled' }, wrong: { ko: '틀림', en: 'wrong' },
}

/** These speak of a page as a whole, or of how things lie beside each other. That is ours here. */
const OF_A_PAGE: ReadonlySet<Check> = new Set<Check>(['blank', 'below', 'margin', 'columns', 'cut', 'edge', 'loose', 'lone', 'uneven', 'seam', 'digits'])
const PALE: ReadonlySet<Check> = new Set<Check>(['contrast', 'contrast.large', 'figure']), COVERED: ReadonlySet<Check> = new Set<Check>(['covered', 'covered.word'])
/** What cannot be used may be pale (WCAG 1.4.3, 1.4.11), and what opens lies over what is below it. */
const isAllowed = ({ check, at = '' }: Measured): boolean => (PALE.has(check) && stateAt(at) === 'disabled') || (COVERED.has(check) && stateAt(at) === 'open')

/** So much in px around a cell shows a ring, and nothing of the next one. */
const EDGE = 7
function cut({ width, channels, data }: Pixels, x: number, y: number, w: number, h: number): Pixels {
  const some = new Uint8Array(w * h * channels)
  for (let row = 0; row < h; row++) some.set(data.subarray(((y + row) * width + x) * channels, ((y + row) * width + x + w) * channels), row * w * channels)
  return { width: w, height: h, channels, data: some }
}
/** The same for the same picture, wherever on the sheet it is. */
function printOf(points: Pixels, { x, y, width, height }: Region): string | undefined {
  const left = Math.max(0, Math.floor(x)), top = Math.max(0, Math.floor(y)), w = Math.min(points.width, Math.ceil(x + width)) - left, h = Math.min(points.height, Math.ceil(y + height)) - top
  return w > 0 && h > 0 ? hash(`${w}x${h} ${prints(cut(points, left, top, w, h)).tiles}`) : undefined
}
function noticedAt(points: Pixels, before: Place, after: Place, line: number): Noticed | undefined {
  const both = [before, after], left = Math.floor(Math.min(...both.map(p => p.reach.left))) - EDGE, top = Math.floor(Math.min(...both.map(p => p.reach.top))) - EDGE
  const right = Math.ceil(Math.max(...both.map(p => p.reach.right))) + EDGE, bottom = Math.ceil(Math.max(...both.map(p => p.reach.bottom))) + EDGE
  if (both.some(({ x, y }) => x + left < 0 || y + top < 0 || x + right > points.width || y + bottom > points.height)) return undefined
  const [was, is] = both.map(({ x, y }) => cut(points, x + left, y + top, right - left, bottom - top))
  return noticed(was!, is!, line)
}

export async function setOut(drawing: Drawing, dress: (frame: Frame) => Promise<void>, frame: Frame, { rows, cells: all }: Kit, lang: string): Promise<{ readonly seen: Seen; readonly came: Came }> {
  const { run } = drawing
  await dress(frame)
  await run(count, CELL, NTH)
  const rules = await run(selectorsIn, MARK), hold = await holding(drawing, true)
  const able = new Map<number, Said & { readonly box: { readonly width: number } }>(), live = new Set<number>(), moving = new Set<number>(), elsewhere = new Set(await run(opensElsewhere, NTH))
  for (const state of IN_TURN) {
    const found = await run(readAble, state, null, waitedOn(rules, state), '', Number.MAX_SAFE_INTEGER, true, NTH, HELD), which: number[] = []
    for (const [i, one] of (found?.able ?? []).entries()) {
      const n = Number.parseInt(one.mark, 10), { row, seat } = all[n]!
      if (state === 'focus' || state === 'disabled') live.add(row)
      if (seat !== state || one.was || (ONCE.has(state) && able.has(n)) || (state === 'open' && elsewhere.has(one.mark))) continue
      able.set(n, able.get(n) ?? one)
      which.push(i)
    }
    await hold.put(state, which)
    for (const n of await run(movingIn, CELL)) moving.add(n)
    // What moves now is not to be taken for what begins with the next one.
    await drawing.settle()
  }
  const lists = (await run(listsIn, CELL)).filter(({ cell }) => all[cell]!.seat === 'open' && !able.has(cell)), list = lists.find(l => l.isDrawn)?.cell
  if (list !== undefined) able.set(list, { typed: false, hand: false, bubble: false, box: { width: COLUMN } })
  const kept = [...all.keys()].filter(n => all[n]!.seat === 'rest' || able.has(n)), cells = kept.map(n => all[n]!)
  await run(leave, kept, CELL, NTH)
  /** A list opens only for whoever presses, and one at a time. It can close when the window gets another size. */
  const openList = async (): Promise<void> => {
    if (list === undefined || await run(isListOpen, kept.indexOf(list), CELL)) return
    await drawing.call('Runtime.evaluate', { expression: `document.querySelectorAll('${CELL}')[${kept.indexOf(list)}].querySelector('select:enabled').showPicker()`, userGesture: true })
  }
  await openList()
  // A state can show letters that nothing at rest does.
  await dress(frame)
  const hung = await run(findHung, CELL, HUNG), laid = layOut(rows.map(r => r.part), cells, await run(reachesAt, WIDTHS, CELL, HUNG))
  const { places } = laid, last: Frame = { ...frame, height: Math.min(frame.height, laid.height) }
  await run(place, places, WIDTHS.at(-1)!, CELL, HUNG)
  await dress(last)
  await openList()
  const seen = await drawing.see(last), whole = { ...seen.whole, width: laid.width }
  await run(paintApart, true, CELL, APART)
  const points = await drawing.pixels(whole, 1)
  await run(paintApart, false, CELL, APART)
  const isOpen = list !== undefined && await run(isListOpen, kept.indexOf(list), CELL)
  const placeOf = new Map(cells.map(({ row, seat }, i) => [`${row} ${seat}`, places[i]!]))
  const tried = cells.flatMap(({ row, seat }, i): Tried[] => {
    if (seat === 'rest' || (kept[i] === list && !isOpen)) return []
    const one = able.get(kept[i]!)!
    // Whoever presses with a mouse sees what the pointer brings before that.
    const before = (seat === 'pressed' ? placeOf.get(`${row} hover`) : undefined) ?? placeOf.get(`${row} rest`)!
    return [{ row, state: seat, able: one, noticed: moving.has(kept[i]!) ? 'moves' : noticedAt(points, before, places[i]!, one.box.width / 2) }]
  })
  // One fault of a part is the same in all of its states.
  const measured = seen.measured.filter(m => !OF_A_PAGE.has(m.check) && !isAllowed(m)).map(m => (m.like === undefined ? m : { ...m, like: atRest(m.like) }))
  const said = laid.names.map(({ x, y, ...of }) => ({ x, y, text: 'part' in of ? of.part : NAMES[of.seat][lang.startsWith('ko') ? 'ko' : 'en'], isPart: 'part' in of }))
  // A cell is shown with its ring and with what opens there, and by the name of a part all of its cells are.
  const boxes = cells.map(({ row, seat }, i) => {
    const { x, y, reach: { left, top, right, bottom } } = places[i]!
    return { mark: markOf(rows[row]!, seat), x: x + left - EDGE, y: y + top - EDGE, width: right - left + 2 * EDGE, height: bottom - top + 2 * EDGE }
  })
  await run(label, said, [...boxes, ...laid.blocks.map(({ part, y, height }) => ({ mark: part, x: 0, y, width: laid.width, height }))], MARK)
  const shut = lists.filter(({ cell }) => cell !== list || !isOpen).map(({ cell, isDrawn }) => ({ row: all[cell]!.row, isDrawn }))
  const spots = Object.fromEntries(boxes.map(({ mark, ...box }, i): [string, Spot] => {
    const { x, y, width, reach } = places[i]!, { at, like } = rows[cells[i]!.row]!, print = printOf(points, box)
    return [mark, { x, y, width, height: Math.ceil(reach.bottom - reach.top), like, ...(print === undefined ? {} : { print }), ...(at === undefined ? {} : { at }) }]
  }))
  return { seen: { ...seen, frame: { ...seen.frame, width: laid.width }, whole, ends: undefined, room: undefined, measured }, came: { tried, live, shut, spots, hung: hung.map(n => cells[n]!.row) } }
}
