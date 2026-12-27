// What a size stands for by itself where a sheet names pages. "menu 390" is
// one of them, and "390" all of them beside each other, so that whoever drew
// them sees them together before they look at one.
import { type Sized, spread } from './board.ts'
import type { Browser } from './eyes/browser.ts'
import type { Frame, Region } from './eyes/look.ts'
import { sizeOf } from './frames.ts'
import type { Shown } from './made.ts'

/** One of the pages on it, and where. */
export interface Lying { readonly page: Shown; readonly at: Region }
export interface Spread extends Sized { readonly frame: Frame; readonly scale: number; readonly pages: readonly Lying[] }
/** A page that is alone at a size is shown whole, as itself. */
export type Together = Spread | { readonly frame: Frame; readonly only: Shown }

/** The pages that are drawn at a size, also those that were asked for at it by their name. */
const pagesAt = (frame: Frame, shown: readonly Shown[]): readonly Shown[] => shown.filter(({ seen }) => sizeOf(seen.frame) === sizeOf(frame))

/** Nothing at a size at which no page found room among the pictures. */
export async function togetherAt(browser: Browser, frame: Frame, shown: readonly Shown[]): Promise<Together | undefined> {
  const pages = pagesAt(frame, shown), [only, second] = pages
  if (!only) return undefined
  if (!second) return { frame, only }
  const { at, ...sheet } = await spread(browser, frame, pages.map(({ picture, seen: { frame: { page = '' }, whole } }) => ({ picture, label: page, width: whole.width, height: whole.height })))
  return { frame, ...sheet, pages: pages.map((page, i) => ({ page, at: at[i]! })) }
}
