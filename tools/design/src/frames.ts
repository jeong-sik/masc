// The sizes a sheet is drawn at, as a person writes them: "390" is a page on
// a screen that wide, "1080x1350" a poster, card or slide of that size.
import type { Frame } from './eyes/look.ts'

const WRITTEN = /^(\d{2,4})(?:x(\d{2,5}))?( dark)?$/
const PHONE = 700, PHONE_HEIGHT = 844, DESK_HEIGHT = 900

export function readFrame(text: string): Frame | undefined {
  const m = WRITTEN.exec(text.trim())
  if (!m) return undefined
  const width = Number(m[1]), height = m[2] ? Number(m[2]) : undefined
  return { width, height: height ?? (width < PHONE ? PHONE_HEIGHT : DESK_HEIGHT), fixed: height !== undefined, dark: !!m[3] }
}
export const nameOf = ({ width, height, fixed, dark }: Frame): string => `${width}${fixed ? `x${height}` : ''}${dark ? ' dark' : ''}`
