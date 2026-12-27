// How much two drawings of one frame have in common, each thing on its own.
// Every share is told with the one from which on it is the same, so nothing is
// decided here.
import type { Answers, Aspect } from '../protocol.ts'
import type { Remembered } from '../remember.ts'
import { type Share, written } from '../share.ts'
import { because } from './because.ts'
import { colour, content, type Measure, scale, shape, shareOf, type } from './common.ts'
import { boundAt, inBoth, paired, titlesOf } from './skeleton.ts'
import { thingsIn } from './things.ts'

/** An edit leaves more than this of a drawing as it was. Of 768 that were tried, at most 25 left less, in any one aspect. */
const MOSTLY = written(0.8)
const LOOKS: readonly (readonly [Aspect, Measure, Share])[] = [['colour', colour, written(1)], ['type', type(MOSTLY), MOSTLY], ['scale', scale, MOSTLY], ['shape', shape, MOSTLY]]
const SAYS: typeof LOOKS = [['content', content, MOSTLY]]

/** One thing alone has no place among others, so a drawing with nothing else is not compared by it. */
const FEWEST = 2
function build(one: Remembered, other: Remembered): Answers['alike']['build'] {
  const [a, b] = [thingsIn(one), thingsIn(other)]
  if (a.all.length < FEWEST || b.all.length < FEWEST) return undefined
  const pairs = paired(a, b), titles = titlesOf(a, b)
  return { share: shareOf(inBoth(a, b, pairs)), from: MOSTLY, near: written(boundAt(a, titles !== undefined)), say: because(a, b, pairs, titles) }
}

export function alike(one: Remembered, other: Remembered): Answers['alike'] {
  // Nobody wrote a specimen, so what it says and how it is built is our own.
  const arePages = !one.specimen && !other.specimen, built = arePages ? build(one, other) : undefined
  return {
    aspects: [...LOOKS, ...(arePages ? SAYS : [])].flatMap(([aspect, measure, from]) => { const share = measure(one, other); return share ? [{ aspect, share, from }] : [] }),
    ...(built ? { build: built } : {}),
  }
}
