// What a value is called in a foundation: by the words that its author has for
// it, or else by its look.
import type { Colour } from '../colour.ts'
import type { Value } from '../expression.ts'
import { NAME, SCREEN } from '../foundation.ts'
import type { Sort } from './decides.ts'
import { spaced } from './kept.ts'
import { sharedAs } from './shared.ts'
import { textOf } from './value.ts'

const HUES: readonly (readonly [to: number, name: string])[] = [[15, 'pink'], [42, 'red'], [75, 'orange'], [112, 'yellow'], [165, 'green'], [205, 'teal'], [280, 'blue'], [328, 'purple']]
/** What a person would call a colour, by its lightness, chroma and hue. */
function hueName({ l, c, h }: Colour): string {
  const name = HUES.find(([to]) => h < to)?.[1] ?? 'pink', isWarm = name === 'orange' || name === 'yellow', isPale = l > 0.88
  // Beside white the eye sees a little colour, and elsewhere it takes it for grey.
  if (c < (isPale ? 0.01 : 0.03) && !(isWarm && l > 0.6 && c > 0.02)) return l > 0.97 ? 'white' : l < 0.22 ? 'black' : 'grey'
  if (isPale && c < 0.06) return isWarm ? 'cream' : `pale-${name}`
  if (isWarm && l < 0.55) return 'brown'
  if (isWarm && c < 0.09) return 'sand'
  return name === 'blue' && l < 0.42 ? 'navy' : name
}
/** What fonts of these weights are called. */
const WEIGHTS: Readonly<Record<string, string>> = { 100: 'thin', 200: 'extralight', 300: 'light', 400: 'regular', 500: 'medium', 600: 'semibold', 700: 'bold', 800: 'extrabold', 900: 'heavy' }
export const PLAIN: Readonly<Record<Sort, string>> = { colour: 'colour', face: 'face', size: 'size', ratio: 'ratio', weight: 'weight', lead: 'leading', track: 'track', space: 'space', measure: 'width', radius: 'radius', line: 'line', shadow: 'shadow', angle: 'angle', time: 'time', curve: 'ease' }

/** What a value is called by its look alone. */
export function plainName(sort: Sort, light: Value): string {
  if (light.kind === 'colour') return hueName(light.colour)
  if (sort === 'weight') return WEIGHTS[textOf(light)] ?? PLAIN.weight
  return light.kind === 'face' && light.families.at(-1)?.toLowerCase() === 'monospace' ? 'mono.face' : PLAIN[sort]
}

/** Two words that begin a line of another kind. */
export const RESERVED: readonly string[] = [SCREEN, 'keep']
/** Any text in the letters of a name, part by part between its full stops, and an é as an e. Empty where it has none of them. */
export const worded = (text: string): string => spaced(text).normalize('NFKD').replace(/\p{M}/gu, '').split('.').map(part => part.replace(/[^a-z\d-]+/g, '-').replace(/^-+|-+$/g, '')).filter(Boolean).join('.')
/** A custom property as a name of a foundation, in the shared spelling where it is the same word. */
export function spelled(property: string): string | undefined {
  const name = worded(property)
  return sharedAs(name)?.role ?? (NAME.test(name) ? name : undefined)
}
