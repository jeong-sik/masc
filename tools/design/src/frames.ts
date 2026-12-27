// The sizes a sheet is drawn at, as a person writes them: "390" is a page on
// a screen that wide, "1080x1350" a poster or card of that size, and named
// presets ("slide", "og", "poster", "card", "a4", "email") expand to their standard sizes.
// "parts" is no size of the page: it asks for the parts of the draft beside each other.
import type { Frame } from './eyes/look.ts'
import { WIDTH } from './parts/layout.ts'

const WRITTEN = /^([1-9]\d{1,3})(?:x([1-9]\d{1,4}))?( dark)?$/, PARTS = /^parts( dark)?$/
export const MEDIA: ReadonlyMap<string, string> = new Map([
  ['slide', '1920x1080'],
  ['og', '1200x630'],
  ['poster', '1080x1350'],
  ['card', '1080x1080'],
  ['a4', '794x1123'],
  ['email', '600'],
])
export const PHONE = 700
const PHONE_HEIGHT = 844
export const DESK: Frame = { width: 1440, height: 900, fixed: false, dark: false }
/** As high as a picture can be. In a low window what opens near its end finds no room below its button. */
const PARTS_HIGH = 16_000

export function readFrame(text: string): Frame | undefined {
  const parts = PARTS.exec(text.trim())
  if (parts) return { width: WIDTH, height: PARTS_HIGH, fixed: false, dark: !!parts[1], parts: true }
  const m = WRITTEN.exec(text.trim().replace(/^[a-z][a-z\d]*/, medium => MEDIA.get(medium) ?? medium))
  if (!m) return undefined
  const width = Number(m[1]), height = m[2] ? Number(m[2]) : undefined
  return { width, height: height ?? (width < PHONE ? PHONE_HEIGHT : DESK.height), fixed: height !== undefined, dark: !!m[3] }
}
/** How wide the screen is that sizes go by. A part is as large as at a desk, however wide the sheet is that it stands on. */
export const screenIn = ({ width, parts }: Pick<Frame, 'width' | 'parts'>): number => (parts ? DESK.width : width)
/** Whether a frame represents a phone screen (narrow, non-fixed viewport) that should emulate touch and a coarse pointer. */
export const isPhone = ({ width, fixed }: Pick<Frame, 'width' | 'fixed'>): boolean => !fixed && width < PHONE
/** How long a page of this height is at a frame. A poster ends where its frame ends, and a page fills its screen. */
export const lengthOf = ({ height, fixed }: Pick<Frame, 'height' | 'fixed'>, page: number): number => (fixed ? height : Math.max(height, page))
export const nameOf = ({ width, height, fixed, dark, parts }: Frame): string => `${parts ? 'parts' : `${width}${fixed ? `x${height}` : ''}`}${dark ? ' dark' : ''}`
