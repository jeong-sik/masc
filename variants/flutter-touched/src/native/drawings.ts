// The drawings of a screen, each of them once, under a name that its code uses
// and that can name a file as well.
import { createHash } from 'node:crypto'
import { naming } from './code.ts'
import type { Drawing, End, Fit } from './screen.ts'

/** What a drawing is said to be can also be its name, unless that is a sentence. */
const SHORT = 16
/** A file can be called that on any disk. */
const FOR_A_FILE = /^[a-z][a-z\d]{0,39}$/i
const ENDS = { Min: 'start', Mid: 'center', Max: 'end' } as const
type Side = keyof typeof ENDS
/** How a drawing lies in a room of another shape, as it says itself. */
export function lying(svg: string): { readonly fit: Exclude<Fit, 'none'>; readonly x: End; readonly y: End } {
  const said = /^<svg\b[^>]*?\spreserveAspectRatio="\s*([^"]*)"/.exec(svg)?.[1] ?? '', [, x = 'Mid', y = 'Mid'] = /^x(Min|Mid|Max)Y(Min|Mid|Max)/.exec(said) ?? []
  return { fit: said.startsWith('none') ? 'fill' : /\bslice\b/.test(said) ? 'cover' : 'contain', x: ENDS[x as Side], y: ENDS[y as Side] }
}
/** The same for a picture of the drawing. In a room of its own shape it fills all of that: a phone that has the room a third of a px lower would show a low and wide one narrower as well. */
export function lyingAsPicture(svg: string): Exclude<Fit, 'none'> {
  const root = /^<svg\b[^>]*>/.exec(svg)?.[0] ?? '', side = (name: string) => Number(new RegExp(`\\s${name}="([\\d.]+)"`).exec(root)?.[1]), [, , across = NaN, down = NaN] = (/\sviewBox="([^"]*)"/.exec(root)?.[1] ?? '').trim().split(/[\s,]+/).map(Number)
  return Math.abs((side('width') * down) / (side('height') * across) - 1) < 0.01 ? 'fill' : lying(svg).fit
}
export interface Drawings {
  readonly nameOf: (one: Pick<Drawing, 'svg' | 'called' | 'means'>) => string
  readonly all: () => readonly { readonly name: string; readonly svg: string }[]
}
/** `nameFor` makes a name of some language out of the words of an author. */
export function drawingsBy(nameFor: (called: string) => string | undefined): Drawings {
  const all = new Map<string, { readonly name: string; readonly svg: string }>(), once = naming()
  return {
    nameOf({ svg, called = '', means: { label = '' } }) {
      const key = createHash('sha256').update(svg).digest('hex'), known = all.get(key)
      if (known) return known.name
      const name = once([called, label.length > SHORT ? '' : label].map(nameFor).find(one => one !== undefined && FOR_A_FILE.test(one)) ?? 'drawing')
      all.set(key, { name, svg })
      return name
    },
    all: () => [...all.values()],
  }
}
