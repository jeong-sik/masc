// What a drawing turned out to be, read from the laid-out page. Scripts of the
// drawing are off there, and so are timers: it only reads.
import { type Boxes, readBoxes } from './boxes.ts'
import { readHeldOpen } from './held-open.ts'
import { inside, type Meant } from './inside.ts'
import { type Meeting, readMeetings } from './meetings.ts'
import { type Block, type Line, readWords, type Words } from './words.ts'

export type { Box, Control, Figure } from './boxes.ts'
export type { Meant, Rect } from './inside.ts'
export type { Meeting } from './meetings.ts'
export type { Block, Line, Point } from './words.ts'

export interface Facts extends Boxes {
  readonly width: number
  readonly height: number
  /** How far the page runs past the right edge of the screen. */
  readonly spill: number
  /** Where `min-width: 0` alone makes such a page fit. */
  readonly heldOpen: readonly string[]
  readonly page: string
  readonly lines: readonly Line[]
  readonly meetings: readonly Meeting[]
  /** By the place that a fault names. */
  readonly meant: Readonly<Record<string, Meant>>
  readonly blocks: readonly Block[]
  readonly families: Words['families']
}

export function readPage(): Facts {
  const tools = inside(), words = readWords(tools), { points, meetings } = readMeetings(words), { root, width } = tools
  // A page that cannot be scrolled sideways cuts off what runs past its edge.
  const spill = tools.stays ? 0 : Math.max(0, root.scrollWidth - width)
  return {
    width, height: Math.ceil(root.scrollHeight), page: tools.hex(tools.ground),
    spill,
    lines: words.lines.map((l, i) => ({ ...l, ...points[i]! })), meetings, blocks: words.blocks, families: words.families,
    ...readBoxes(tools), meant: tools.meant, heldOpen: spill ? readHeldOpen(tools) : [],
  }
}
readPage.uses = [inside, readWords, readMeetings, readBoxes, readHeldOpen]
