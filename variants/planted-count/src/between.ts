// Widths that nobody asked to see, and at which a page breaks more easily than
// at those that were: the narrowest of its screens, and where its rules change.
import type { Frame } from './eyes/look.ts'
import { SCREEN } from './foundation.ts'
import { isPhone, readFrame } from './frames.ts'
import type { Values } from './values.ts'

const LENGTH = String.raw`([\d.]+)(px|r?em)`, WIDTH = String.raw`(?:width|inline-size)`, OP = String.raw`(<=|>=|<|>)`, EM = 16
const RULE = /^@(?:media|container)(?![\w-])/i
const LEGACY = new RegExp(`(?<![\\w-])(min|max)-${WIDTH}:\\s*${LENGTH}`, 'gi')
const FORWARD = new RegExp(`(?<![\\w-])${WIDTH}\\s*${OP}\\s*${LENGTH}`, 'gi')
const REVERSE = new RegExp(`${LENGTH}\\s*${OP}\\s*${WIDTH}(?![\\w-])`, 'gi')

const before = (px: number) => Math.ceil(px) - 1
const toPx = (number: string | undefined, unit: string | undefined): number | undefined => {
  const value = Number(number)
  return Number.isFinite(value) && unit ? value * (unit.toLowerCase() === 'px' ? 1 : EM) : undefined
}

/** The last width before each change, in the `@media` and `@container` width conditions that rules stand under. */
export function turnsIn(conditions: Iterable<string>): number[] {
  const found = new Set<number>()
  const record = (px: number | undefined, lower: boolean) => { if (px !== undefined) found.add(lower ? before(px) : Math.floor(px)) }
  for (const condition of conditions) {
    for (const one of condition.split(/(?=@)/)) {
      if (!RULE.test(one)) continue
      for (const [, kind, number, unit] of one.matchAll(LEGACY)) record(toPx(number, unit), kind?.toLowerCase() === 'min')
      for (const [, op, number, unit] of one.matchAll(FORWARD)) record(toPx(number, unit), op === '>=' || op === '<')
      for (const [, number, unit, op] of one.matchAll(REVERSE)) record(toPx(number, unit), op === '<=' || op === '>')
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

/** What nobody saw of a page that was seen on wide screens alone: all below the narrowest of them, and the widths there at which its rules change. */
export interface Below { readonly narrowest: number; readonly turns: readonly number[] }
/** None where one of the screens was a phone, and for a poster. */
export function below(seen: readonly Frame[], conditions: Iterable<string>): Below | undefined {
  const widths = seen.filter(f => !f.fixed).map(f => f.width), narrowest = Math.min(...widths)
  if (!widths.length || seen.some(isPhone)) return undefined
  // What a rule says of a container is no width of the screen: on a wide one a container can be narrow.
  const ofScreens = [...conditions].flatMap(condition => condition.split(/(?=@)/)).filter(one => one.startsWith('@media'))
  return { narrowest, turns: turnsIn(ofScreens).filter(turn => turn < narrowest) }
}
