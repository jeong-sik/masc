// The sizes a sheet is drawn at, as a person writes them: "390" is a page on
// a screen that wide, "1080x1350" a poster or card of that size, and named
// presets ("slide", "og", "poster", "card", "a4", "email") expand to their standard sizes.
// Where a sheet has several pages, "menu 390" is one of them, and "390" stands for all.
import type { Frame } from './eyes/look.ts'
import { few } from './few.ts'
import { isPageName } from './page-name.ts'

const SIZE = /^([1-9]\d{1,3})(?:x([1-9]\d{1,4}))?$/
export const MEDIA: ReadonlyMap<string, string> = new Map([
  ['slide', '1920x1080'],
  ['og', '1200x630'],
  ['poster', '1080x1350'],
  ['card', '1080x1080'],
  ['a4', '794x1123'],
  ['email', '600'],
])
export const PHONE = 700
const PHONE_HEIGHT = 844, DESK_HEIGHT = 900

export function readFrame(text: string): Frame | undefined {
  const words = text.trim().split(' '), dark = words.length > 1 && words.at(-1) === 'dark'
  // A page is never named without a size, so "card" is a size and "card 390" a page that is called so.
  const [size = '', page, ...more] = words.slice(0, dark ? -1 : undefined).reverse(), [, wide, high] = SIZE.exec(MEDIA.get(size) ?? size) ?? []
  if (wide === undefined || more.length || (page !== undefined && !isPageName(page))) return undefined
  const width = Number(wide), height = high === undefined ? undefined : Number(high)
  return { ...(page === undefined ? {} : { page }), width, height: height ?? (width < PHONE ? PHONE_HEIGHT : DESK_HEIGHT), fixed: height !== undefined, dark }
}
/** Whether a frame represents a phone screen (narrow, non-fixed viewport) that should emulate touch and a coarse pointer. */
export const isPhone = ({ width, fixed }: Pick<Frame, 'width' | 'fixed'>): boolean => !fixed && width < PHONE
/** How long a page of this height is at a frame. A poster ends where its frame ends, and a page fills its screen. */
export const lengthOf = ({ height, fixed }: Pick<Frame, 'height' | 'fixed'>, page: number): number => (fixed ? height : Math.max(height, page))
/** Its name without that of a page. */
export const sizeOf = ({ width, height, fixed, dark }: Frame): string => `${width}${fixed ? `x${height}` : ''}${dark ? ' dark' : ''}`
export const nameOf = (frame: Frame): string => `${frame.page === undefined ? '' : `${frame.page} `}${sizeOf(frame)}`

/**
 * Some of all frames in the fewest words: the pages that they are every size
 * of, or the sizes that they are every page at. None when they are all.
 */
export function apart(some: readonly Frame[], all: readonly Frame[]): readonly string[] {
  const names = new Set(some.map(nameOf)), are = (alike: (frame: Frame) => boolean) => all.every(frame => !alike(frame) || names.has(nameOf(frame)))
  if (are(() => true)) return []
  const pages = new Set(some.map(({ page }) => page)), sizes = new Set(some.map(sizeOf))
  if (are(({ page }) => pages.has(page))) return [few([...pages].map(page => page ?? ''))]
  return are(frame => sizes.has(sizeOf(frame))) ? [...sizes] : [few([...names])]
}

/** All of them in few words, with the pages that have the same sizes together: "home and menu at 390, 1440; share at 1200x630". */
export const together = (frames: readonly Frame[]): string => {
  const alike = Map.groupBy(Map.groupBy(frames, ({ page }) => page), ([, own]) => own.map(sizeOf).join(', '))
  return [...alike].map(([sizes, all]) => { const pages = all.flatMap(([page]) => page ?? []); return pages.length ? `${few(pages)} at ${sizes}` : sizes }).join('; ')
}
