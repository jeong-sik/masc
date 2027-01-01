// What a writer of code is given, and what it gives back. There is one for
// every toolkit.
import type { Hex } from '../colour.ts'
import type { Loss } from '../loss.ts'
import type { Screen } from './screen.ts'
import type { Typeface } from './typeface.ts'

export interface Given {
  readonly name: string
  readonly screen: Screen
  readonly faces: ReadonlyMap<string, Typeface>
  /** The colours that the design has a name for. */
  readonly named: ReadonlyMap<Hex, string>
  /** The text of every picture that is a drawing, by its file. */
  readonly svgs?: ReadonlyMap<string, string>
  /** Whether every view tells where it came to lie, for scripts/phone.ts. */
  readonly tells?: boolean
}
export interface Made {
  readonly files: ReadonlyMap<string, string>
  /** What the code asks for by its file. These lie in folders that all toolkits share. */
  readonly fonts: readonly Typeface[]
  readonly pictures: readonly string[]
  /** What this toolkit has no word for. */
  readonly lost: readonly Loss[]
}
