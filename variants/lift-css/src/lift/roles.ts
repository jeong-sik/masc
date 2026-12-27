// How the choices of a page look in the drawing.
import { toHex } from '../colour.ts'
import type { Choice } from './choices.ts'

/** What a colour came to in the drawing. */
export function shownAs(c: Choice): string | undefined {
  const plain = c.worn.find(w => w.screen === 'wide' && /^(?:color|fill|stroke|background-color|border-.*-color)$/.test(w.property))
  return plain?.by.styles[plain.property] ?? (c.light.kind === 'colour' ? toHex(c.light.colour) : undefined)
}
