// The sizes a sheet is drawn at, as a person writes them: "390" is a page on
// a screen that wide, "1080x1350" a poster or card of that size, and "slide"
// the one size that slides have.
import type { Frame } from './eyes/look.ts'

const WRITTEN = /^([1-9]\d{1,3})(?:x([1-9]\d{1,4}))?( dark)?$/
const MEDIA = new Map([['slide', '1920x1080']])
const PHONE = 700, PHONE_HEIGHT = 844, DESK_HEIGHT = 900

export function readFrame(text: string): Frame | undefined {
  const m = WRITTEN.exec(text.trim().replace(/^[a-z]+/, medium => MEDIA.get(medium) ?? medium))
  if (!m) return undefined
  const width = Number(m[1]), height = m[2] ? Number(m[2]) : undefined
  return { width, height: height ?? (width < PHONE ? PHONE_HEIGHT : DESK_HEIGHT), fixed: height !== undefined, dark: !!m[3] }
}
/** How long a page of this height is at a frame. A poster ends where its frame ends, and a page fills its screen. */
export const lengthOf = ({ height, fixed }: Pick<Frame, 'height' | 'fixed'>, page: number): number => (fixed ? height : Math.max(height, page))
export const nameOf = ({ width, height, fixed, dark }: Frame): string => `${width}${fixed ? `x${height}` : ''}${dark ? ' dark' : ''}`
