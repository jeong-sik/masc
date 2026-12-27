/** What a person types to find a model: words of its name, and after them how hard it thinks and how much it reads at once, as in `sol xhigh 180k`. The terminal reads it alike. */

import { ALL_EFFORTS } from './step-draft'
import { readTokens } from './words'

export interface Typed {
  readonly name: string
  readonly effort: string | null
  readonly window: number | null
  /** The words of the name that a shorter reading takes for the effort or the size. */
  readonly doubtful: readonly string[]
}

export const isEffort = (word: string): boolean => ALL_EFFORTS.includes(word.toLowerCase())

/** The least that is a size. A smaller number is a version, and so is `2507` without a `k` or an `m`. */
const LEAST_SIZE = 1_000
const LEAST_PLAIN_SIZE = 10_000

function sizeOf(word: string): number | null {
  const tokens = readTokens(word)
  return tokens !== null && tokens >= (/[km]$/i.test(word) ? LEAST_SIZE : LEAST_PLAIN_SIZE) ? tokens : null
}

/** The ways to read it, the longest name first: `max` and `1m` can also belong to a name. */
export function readings(text: string): readonly [Typed, ...Typed[]] {
  const words = text.trim().split(/\s+/)
  const cuts: { readonly length: number; readonly effort: string | null; readonly window: number | null }[] = []
  let shortest = words.length
  let effort: string | null = null
  let window: number | null = null
  for (const word of words.slice(1).reverse()) {
    const size = sizeOf(word)
    if (effort === null && isEffort(word)) effort = word.toLowerCase()
    else if (window === null && size !== null) window = size
    else break
    shortest -= 1
    cuts.push({ length: shortest, effort, window })
  }
  const read = ({ length, ...values }: { readonly length: number; readonly effort: string | null; readonly window: number | null }): Typed =>
    ({ name: words.slice(0, length).join(' '), ...values, doubtful: words.slice(shortest, length) })
  return [read({ length: words.length, effort: null, window: null }), ...cuts.map(read)]
}
