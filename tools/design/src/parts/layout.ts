// Where the cells of a sheet of parts lie. Two drafts of one set are compared by
// laying one sheet over the other. So a cell has to lie at the same place in both,
// though a button is a few px higher in one of them.
import type { State } from '../protocol.ts'

/** What opens comes last, since it takes the most room and has no other cell to its right. */
export const STATES: readonly State[] = ['hover', 'focus', 'pressed', 'checked', 'disabled', 'wrong', 'open']
/** A part as it is, or what happens to it. Each has a column, in this order. */
export type Seat = 'rest' | State
export const SEATS: readonly Seat[] = ['rest', ...STATES]
const NAMES: Readonly<Record<Seat, { readonly ko: string; readonly en: string }>> = {
  rest: { ko: '평소', en: 'at rest' }, hover: { ko: '마우스 올림', en: 'hover' }, focus: { ko: '포커스', en: 'focus' }, pressed: { ko: '누름', en: 'pressed' },
  open: { ko: '펼침', en: 'open' }, checked: { ko: '고름', en: 'checked' }, disabled: { ko: '못 씀', en: 'disabled' }, wrong: { ko: '틀림', en: 'wrong' },
}
/** What is written over such a column. `lang` is that of the page. */
export const called = (seat: Seat, lang: string): string => NAMES[seat][/^ko\b/i.test(lang) ? 'ko' : 'en']
/** `row` is the place of a kind of a part in the list of all kinds. */
export interface Cell { readonly row: number; readonly seat: Seat }

/** How far what stands in a cell reaches, in px from the upper left corner of the cell: `left` and `top` are 0 or less. */
export interface Reach {
  readonly left: number; readonly top: number; readonly right: number; readonly bottom: number
  /** So many boxes in it hold more than they have room for. */
  readonly full: number
}
export interface Place { readonly x: number; readonly y: number; readonly width: number; readonly reach: Reach }
/** What is written on the sheet: the name of a part, or that of a state. */
export type Name = { readonly x: number; readonly y: number } & ({ readonly part: string } | { readonly seat: Seat })
/** All that is shown of a part, over the whole width. */
export interface Block { readonly part: string; readonly y: number; readonly height: number }
export interface Laid { readonly places: readonly Place[]; readonly names: readonly Name[]; readonly blocks: readonly Block[]; readonly width: number; readonly height: number }

// In px.
const PADDING = 24, GAP = 16, HEAD = 48, SIDE = 112
/** Of the names of states below that of their part. */
const NAMED = 24
/** Rows lie on steps, with at least `CLEAR` between two of them. So buttons of up to 36px take one step, and larger ones and fields with their labels take two. */
const STEP = 48, CLEAR = 12
/** What opens differs more from draft to draft, and with it how wide the sheet has to be. */
const OPEN_STEP = 3 * STEP, WIDE_STEP = 120
export const COLUMN = 200
/** So wide can something be that opens beside the other states. */
const OPENED = 480
const across = (columns: number) => columns * COLUMN + (columns - 1) * GAP
/** Of the window, so that all states have a column. */
export const WIDTH = 2 * PADDING + across(STATES.length) + GAP + OPENED
/** The widths that a part is tried at. The last one leaves room beside it for the names of the states. */
export const WIDTHS: readonly number[] = [...STATES.map((_, i) => across(i + 1)), WIDTH - 2 * PADDING - SIDE]
/** Text that is squeezed gets higher. By more than this it is too narrow. */
const TALLER = 2

const stepped = (px: number, step: number) => Math.ceil(px / step) * step

/**
 * A part has a column for each of its states, and where it is too wide for that
 * its states stand one below the other. `parts` are those of the rows, and
 * `reached` is how far each cell reaches at each of the widths.
 */
export function layOut(parts: readonly string[], cells: readonly Cell[], reached: readonly (readonly Reach[])[]): Laid {
  const columns = SEATS.filter(seat => cells.some(c => c.seat === seat)), columnOf = (seat: Seat) => PADDING + columns.indexOf(seat) * (COLUMN + GAP)
  const places: Place[] = [], names: Name[] = [], blocks: Block[] = [], last = WIDTHS.length - 1, at = (w: number, i: number): Reach => reached[w]![i]!
  /** Whether a cell has room for all that is in it at this width, as it has at the widest. */
  const holds = (w: number, i: number): boolean => {
    const { left, right, bottom, full } = at(w, i), best = at(last, i), { seat } = cells[i]!, wide = seat !== 'open' ? WIDTHS[w]! : w ? WIDTHS[last]! : OPENED
    return right - left <= wide + GAP / 2 && full <= best.full && (seat !== 'rest' || bottom <= TALLER * best.bottom)
  }
  let y = PADDING, end = PADDING + COLUMN
  for (const [part, its] of Map.groupBy(cells.keys(), i => parts[cells[i]!.row]!)) {
    const fits = WIDTHS.findIndex((_, w) => its.every(i => holds(w, i))), w = fits < 0 ? last : fits, width = WIDTHS[w]!, top = y
    const inColumns = w === 0 && its.every(i => cells[i]!.seat === 'open' || at(0, i).left >= -GAP / 2), beside = PADDING + SIDE + stepped(-Math.min(...its.map(i => at(w, i).left)), GAP)
    names.push({ x: PADDING, y, part })
    if (inColumns) for (const seat of new Set(its.map(i => cells[i]!.seat))) names.push({ x: columnOf(seat), y: y + NAMED, seat })
    y += HEAD
    for (const row of Map.groupBy(its, i => cells[i]!.row).values()) for (const line of inColumns ? [row] : row.map(i => [i])) {
      const up = stepped(-Math.min(...line.map(i => at(w, i).top)), STEP), down = Math.max(...line.map(i => at(w, i).bottom)), opens = line.some(i => cells[i]!.seat === 'open')
      for (const i of line) {
        const { seat } = cells[i]!, reach = at(w, i), x = !inColumns ? beside : seat === 'open' ? columnOf(seat) + stepped(-reach.left, GAP) : columnOf(seat)
        places[i] = { x, y: y + up, width, reach }
        if (!inColumns) names.push({ x: PADDING, y: y + up, seat })
        end = Math.max(end, x + Math.max(width, reach.right))
      }
      y += stepped(up + down + CLEAR, opens ? OPEN_STEP : STEP)
    }
    blocks.push({ part, y: top, height: y - top })
    y += STEP
  }
  return { places, names, blocks, width: Math.min(WIDTH, stepped(end + PADDING, WIDE_STEP)), height: Math.max(STEP, y - STEP + PADDING) }
}
