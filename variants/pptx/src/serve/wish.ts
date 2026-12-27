// What is asked of a release for paper, in the words of whoever asked.
import type { Wish } from '../carry/print.ts'
import { readBleed, readSize } from '../carry/sizes.ts'
import type { Frame } from '../eyes/look.ts'
import type { Page } from '../specimen.ts'
import { refuse } from './refused.ts'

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
