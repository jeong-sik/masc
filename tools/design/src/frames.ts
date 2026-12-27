// The sizes a sheet is drawn at, as a person writes them: "390" is a page on
// a screen that wide, "1080x1350" a poster or card of that size, and named
// presets ("slide", "og", "poster", "card", "a4", "email") expand to their standard sizes.
import type { Frame } from './eyes/look.ts'
import { few } from './few.ts'

const WRITTEN = /^([1-9]\d{1,3})(?:x([1-9]\d{1,4}))?( dark)?$/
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
  const m = WRITTEN.exec(text.trim().replace(/^[a-z][a-z\d]*/, medium => MEDIA.get(medium) ?? medium))
  if (!m) return undefined
  const width = Number(m[1]), height = m[2] ? Number(m[2]) : undefined
  return { width, height: height ?? (width < PHONE ? PHONE_HEIGHT : DESK_HEIGHT), fixed: height !== undefined, dark: !!m[3] }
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
