// What a drawing is remembered by, so that a later one can be told apart from
// it in words, and a place on it can be pointed at. Plain JSON: it is kept as
// long as its draft is.
import type { Built } from './built.ts'
import { toHex } from './colour.ts'
import { plain } from './css.ts'
import type { Frame, Region } from './eyes/look.ts'
import type { Placed } from './eyes/nodes.ts'
import type { Facts } from './eyes/page.ts'
import type { Prints } from './eyes/prints.ts'
import type { Worn } from './eyes/worn.ts'
import type { Value } from './expression.ts'
import { SCREEN } from './foundation.ts'
import { lengthOf } from './frames.ts'
import type { Shown } from './made.ts'
import { at } from './outline.ts'
import type { Sha } from './protocol.ts'
import { screenOf, type Settled, type Values } from './values.ts'

/** What a name of the foundation comes to in this frame, the names that it is made of, and how it was written. */
export interface Named { readonly kind: Value['kind']; readonly is: string; readonly needs: readonly string[]; readonly text: string }

/** How the words of an element were set. */
export interface Lined {
  readonly align: string
  readonly vertical: boolean
  /** The characters in each line. */
  readonly chars: readonly number[]
  /** From where to where its lines reach, in px of the page. */
  readonly x: number; readonly right: number
}

export interface Remembered {
  readonly frame: Frame
  /** All pages of the sheet, where it names some. This is one of them. */
  readonly among: readonly string[]
  /** Nobody had written a page, so its elements are those of a specimen. */
  readonly specimen?: true
  /** Of its picture. */
  readonly width: number; readonly height: number
  /** How far the page goes on, which can be further than its picture. */
  readonly long: number
  readonly names: Readonly<Record<string, Named>>
  readonly nodes: readonly Placed[]
  readonly worn: Worn
  /** In how many sizes, weights and faces its words are set, as a promise counts them. */
  readonly many: { readonly sizes: number; readonly weights: number; readonly faces: number }
  /** The parts in it. */
  readonly built: Built
  /** By the mark of the element that holds them. */
  readonly lined: Readonly<Record<string, Lined>>
  readonly prints: Prints
}

/** What a picture of several pages is remembered by. */
export interface Gathered {
  readonly frame: Frame
  /** The pages on it stand at so much of their size. */
  readonly scale: number
  /** Where each of them lies, down to the end of its first screen, and the name of its own facts. */
  readonly lying: readonly (Region & { readonly facts: Sha })[]
}

function linedOf({ blocks }: Facts): Record<string, Lined> {
  const found: Record<string, Lined> = {}
  for (const { at: place, align, vertical, rows } of blocks) {
    const mark = place.split(' > ')[0]!, before = found[mark], all = rows.toSorted((a, b) => a.y - b.y || a.x - b.x)
    found[mark] = {
      align, vertical, chars: [...(before?.chars ?? []), ...all.map(r => r.chars)],
      x: Math.min(before?.x ?? Infinity, ...all.map(r => r.x)), right: Math.max(before?.right ?? -Infinity, ...all.map(r => r.right)),
    }
  }
  return found
}

/** A value as it is told: a length at this width, a colour in hex. */
function told(value: Value, values: Values, width: number): string {
  switch (value.kind) {
    case 'number': return `${plain(at(value, screenOf(values), width))}${value.unit}`
    case 'colour': return toHex(value.colour)
    case 'face': return value.families.join(', ')
    case 'curve': return `curve(${value.points.map(plain).join(', ')})`
    case 'shadow': return `${[value.x, value.y, value.blur].map(v => told(v, values, width)).join(' ')} ${toHex(value.colour)}`
  }
}

export function remember({ seen: { frame, whole, facts, nodes, worn, prints, counts }, built }: Pick<Shown, 'seen' | 'built'>, values: Values, among: readonly string[], specimen = false): Remembered {
  const named = ({ light, dark, needs, text }: Settled): Named => {
    const value = (frame.dark ? dark : undefined) ?? light, fluid = value.kind === 'number' && value.narrow !== value.wide && values.has(SCREEN)
    return { kind: value.kind, is: told(value, values, frame.width), needs: fluid ? [...needs, SCREEN] : needs, text }
  }
  const names = Object.fromEntries([...values].map(([name, settled]) => [name, named(settled)]))
  return { frame, among, ...(specimen ? { specimen } : {}), width: whole.width, height: whole.height, long: lengthOf(frame, facts.height), names, nodes, worn, many: { sizes: counts.sizes.length, weights: counts.weights.length, faces: counts.faces.length }, built, lined: linedOf(facts), prints }
}
