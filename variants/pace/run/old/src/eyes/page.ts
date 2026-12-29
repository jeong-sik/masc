// What a drawing turned out to be, read from the laid-out page. Nothing of its
// own runs there, and no timer does: it only reads.
import type { SemanticA11y } from '../a11y.ts'
import type { Hex } from '../colour.ts'
import { type Boxes, readBoxes } from './boxes.ts'
import { breaks } from './breaks.ts'
import { readHeldOpen } from './held-open.ts'
import { inside } from './inside.ts'
import { readUnmoved, type Unmoved } from './keyframes.ts'
import { type Meeting, readMeetings } from './meetings.ts'
import { type Pattern, patternOf } from './nodes.ts'
import { type Pressed, readPressed } from './pressed.ts'
import { readSemanticA11y } from './semantic.ts'
import { setting } from './setting.ts'
import { readTooWide } from './too-wide.ts'
import { readTyped } from './typed.ts'
import { readUnread, type Unread } from './unread.ts'
import { type Block, type Line, readWords, type Writing } from './words.ts'

export type { Area, Control, Figure, Picture } from './boxes.ts'
export type { Meeting } from './meetings.ts'
export type { Pressed } from './pressed.ts'
export type { Block, Line, Point, Writing } from './words.ts'

export interface Facts extends Boxes {
  readonly width: number
  readonly height: number
  /** How far the page runs past the edge of the screen: the right one, or the left where it is written from the right. */
  readonly spill: number
  /** What makes it run so far, the widest first. */
  readonly tooWide: readonly string[]
  /** Where `min-width: 0` alone makes such a page fit. */
  readonly heldOpen: readonly string[]
  /** It begins at its right side and goes on to the left. */
  readonly back: boolean
  /** Where it ends, if it cannot be scrolled down. */
  readonly end: number | null
  /** The colour that everything stands on, and what lies over that colour. */
  readonly page: Hex
  readonly behind: Pattern | undefined
  readonly lines: readonly Line[]
  /** What stands in the fields of a form. */
  readonly typed: readonly Writing[]
  readonly meetings: readonly Meeting[]
  readonly pressed: readonly Pressed[]
  /** What authors wrote into data-meant, by the place that it holds for, the nearest first. */
  readonly meant: Readonly<Record<string, readonly string[]>>
  /** Each of these as it is written, by the place. */
  readonly marked: readonly { readonly at: string; readonly say: string }[]
  readonly blocks: readonly Block[]
  /** The names of animations that no @keyframes has. */
  readonly unmoved: readonly Unmoved[]
  /** What stands on the page and is in none of the above. */
  readonly unread: readonly Unread[]
  /** Deterministic semantic accessibility facts (form labels, headings, main landmark). */
  readonly a11y: SemanticA11y
}

/** `lost` is the attribute that holds the address of a picture that was taken out of the page. `inside` says what the others hold. */
export function readPage(mark: string, lost: string, held: string): Facts {
  const tools = inside(mark, held), words = readWords(tools), { again, meetings } = readMeetings(words), { root, width } = tools
  // Those that the lines were set on. A canvas of the page itself stands in its body.
  for (const sheet of document.head.querySelectorAll('canvas')) sheet.remove()
  // A page that cannot be scrolled sideways cuts off what runs past its edge.
  const spill = tools.stays ? 0 : Math.max(0, root.scrollWidth - width)
  return {
    width, height: Math.ceil(root.scrollHeight), end: tools.end, page: tools.hex(tools.under(document.body) ?? tools.ground),
    behind: [document.body, root].map(e => patternOf(tools.style(e).backgroundImage)).find(Boolean),
    spill, back: tools.back,
    lines: words.lines.map((l, i) => ({ ...l, ...again[i]! })), typed: readTyped(tools), meetings, blocks: words.blocks,
    ...readBoxes(tools, words.lines, lost), pressed: readPressed(tools), unmoved: readUnmoved(tools),
    unread: [...readUnread(tools), ...(words.more ? [{ why: 'rest' as const, at: words.lines.at(-1)!.at }] : [])],
    marked: tools.marked(), meant: tools.meant,
    heldOpen: spill ? readHeldOpen(tools) : [], tooWide: spill ? readTooWide(tools) : [],
    a11y: readSemanticA11y(tools),
  }
}
readPage.uses = [inside, setting, breaks, readWords, readMeetings, readTyped, readBoxes, readPressed, readUnmoved, readUnread, patternOf, readHeldOpen, readTooWide, readSemanticA11y]
