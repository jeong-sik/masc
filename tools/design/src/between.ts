// Widths that nobody asked to see, and at which a page breaks more easily than
// at those that were: the narrowest of its screens, and where its rules change.
import type { Frame } from './eyes/look.ts'
import { SCREEN } from './foundation.ts'
import { readFrame } from './frames.ts'
import type { Values } from './values.ts'

const LENGTH = String.raw`([\d.]+)(px|r?em)`, WIDTH = String.raw`(?:width|inline-size)`, EM = 16
const RULE = /^@(?:media|container)(?![\w-])/i
/** What a condition of `@media` or `@container` says of the width, and the last width, in px, before it says something else. */
const TURNS = [
  { said: new RegExp(`(?<![\\w-])min-${WIDTH}:\\s*${LENGTH}|(?<![\\w-])${WIDTH}\\s*(?:>=|<(?!=))\\s*${LENGTH}|${LENGTH}\\s*(?:<=|>(?!=))\\s*${WIDTH}(?![\\w-])`, 'gi'), last: (px: number) => Math.ceil(px) - 1 },
  { said: new RegExp(`(?<![\\w-])max-${WIDTH}:\\s*${LENGTH}|(?<![\\w-])${WIDTH}\\s*(?:<=|>(?!=))\\s*${LENGTH}|${LENGTH}\\s*(?:>=|<(?!=))\\s*${WIDTH}(?![\\w-])`, 'gi'), last: Math.floor },
]

/** The last width before each change, in the `@media` and `@container` width conditions that rules stand under. */
export function turnsIn(conditions: Iterable<string>): number[] {
  const found = new Set<number>()
  for (const condition of conditions) {
    for (const one of condition.split(/(?=@)/)) {
      if (!RULE.test(one)) continue
      for (const { said, last } of TURNS) {
        for (const match of one.matchAll(said)) {
          const [number, unit] = match.slice(1).filter(part => part !== undefined)
          const value = Number(number)
          if (!Number.isFinite(value) || !unit) continue
          found.add(last(value * (unit.toLowerCase() === 'px' ? 1 : EM)))
        }
      }
    }
  }
  return [...found].sort((a, b) => a - b)
}

/** What is measured too, the widths that break most easily first. A poster has the one size that it was asked for. */
export function between(frames: readonly Frame[], conditions: Iterable<string>, values: Values): Frame[] {
  const open = frames.filter(f => !f.fixed), asked = open.map(f => f.width)
  if (!open.length) return []
  const low = Math.min(...asked), high = Math.max(...asked), turns = turnsIn(conditions).filter(turn => turn >= low && turn < high)
  const screen = values.get(SCREEN)?.light, narrowest = screen?.kind === 'number' && screen.narrow < low ? [Math.ceil(screen.narrow)] : []
  // The arrangement for wide screens has least room where it begins.
  const widths = new Set([...narrowest, ...turns.map(turn => turn + 1), ...turns].filter(width => !asked.includes(width)))
  return [...widths].flatMap(width => readFrame(`${width}${open[0]!.dark ? ' dark' : ''}`) ?? [])
}
