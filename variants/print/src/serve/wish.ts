// What is asked of a release for paper, in the words of whoever asked, and what
// comes of it.
import { OF_EMOJI, type Printed, type Wish } from '../carry/print.ts'
import { readBleed, readSize } from '../carry/sizes.ts'
import type { Frame } from '../eyes/look.ts'
import { nameOf } from '../frames.ts'
import type { Page } from '../specimen.ts'
import { refuse, Refused } from './refused.ts'

export interface Asked { readonly size?: string | undefined; readonly bleed?: string | undefined }

/** The frames of these that can go to a printer: each of a fixed size, and none of a page that nobody has written yet. Where something was asked for paper, there has to be one. */
export function sheetsOf(page: Page, frames: readonly Frame[], asked: Asked | undefined): readonly Frame[] {
  const sheets = page.specimen ? [] : frames.filter(f => f.fixed)
  if (!asked || sheets.length) return sheets
  return refuse('unreadable', page.specimen ? 'there is no page yet that could be printed; send one, and draw it at the size of its sheet, such as 1080x1350' : 'none of these drawings has a fixed size, so none can be printed; draw the page at the size of its sheet, such as 1080x1350')
}

export function wishOf({ size, bleed }: Asked = {}): Wish {
  return {
    size: size === undefined ? undefined : readSize(size) ?? refuse('unreadable', `"${size}" is not a size for print; write paper such as A3 or 297x420mm, with @200 behind it for 200 dots to an inch, or px such as 4320x5400`),
    bleed: bleed === undefined ? undefined : readBleed(bleed) ?? refuse('unreadable', `"${bleed}" is not how much is to be cut off on each side; write it in mm, such as 3mm`),
  }
}

/** What comes of a sheet in its turn. One that takes too much is no reason to go without the others, nor without what had come of it by then. */
export async function printedIn(turn: (work: () => Promise<void>) => Promise<void>, sheet: Frame, parts: AsyncIterable<Printed>): Promise<readonly Printed[]> {
  const came: Printed[] = []
  await turn(async () => { for await (const part of parts) came.push(part) }).catch((problem: unknown) => {
    if (!(problem instanceof Refused) || problem.why !== 'too_heavy') throw problem
    came.push({ files: [], say: [], lost: [{ in: 'print/', what: nameOf(sheet), outcome: 'dropped', say: `There is no ${came.length ? 'PDF' : 'PNG or PDF'} for print: ${problem.message}.${OF_EMOJI}` }] })
  })
  return came
}
