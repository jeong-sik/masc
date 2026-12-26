// What a drawing turned out to be, read from the laid-out page. Scripts of the
// drawing are off there, and so are timers: it only reads.
import { type Boxes, readBoxes } from './boxes.ts'
import { inside, type Meant } from './inside.ts'
import { type Meeting, readMeetings } from './meetings.ts'
import { setting } from './setting.ts'
import { readUnread, type Unread } from './unread.ts'
import { type Block, type Line, readWords, type Words } from './words.ts'

export type { Area, Box, Control, Figure } from './boxes.ts'
export type { Meant, Rect } from './inside.ts'
export type { Meeting } from './meetings.ts'
export type { Block, Line, Point } from './words.ts'

export interface Facts extends Boxes {
  readonly width: number
  readonly height: number
  /** How far the page runs past the right edge of the screen. */
  readonly spill: number
  readonly page: string
  readonly lines: readonly Line[]
  readonly meetings: readonly Meeting[]
  /** By the place that a fault names. */
  readonly meant: Readonly<Record<string, Meant>>
  readonly blocks: readonly Block[]
  readonly families: Words['families']
  /** What stands on the page and is in none of the above. */
  readonly unread: readonly Unread[]
}

export function readPage(): Facts {
  const tools = inside(), words = readWords(tools), { again, meetings } = readMeetings(words), { root, width } = tools
  return {
    width, height: Math.ceil(root.scrollHeight), page: tools.hex(tools.ground),
    // A page that cannot be scrolled sideways cuts off what runs past its edge.
    spill: tools.stays ? 0 : Math.max(0, root.scrollWidth - width),
    lines: words.lines.map((l, i) => ({ ...l, ...again[i]! })), meetings, blocks: words.blocks, families: words.families,
    ...readBoxes(tools), unread: [...readUnread(tools), ...(words.more ? [{ why: 'rest' as const, at: words.lines.at(-1)!.at }] : [])], meant: tools.meant,
  }
}
readPage.uses = [inside, setting, readWords, readMeetings, readBoxes, readUnread]
