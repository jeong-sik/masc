// The text of a sheet: the rules that every design has, then its own, and what
// they are for.
import { colophonStyle } from './colophon.ts'
import { drawingStyle } from './drawings.ts'
import { type Facts, painted } from './facts.ts'
import { common, otherSide, smallest, wording, worn } from './kit.ts'
import { openingStyle } from './opening.ts'
import type { Style } from './styles.ts'

/** The rules for one foundation. `styles` are worn beside those that it decides. */
export const rulesFor = (facts: Facts, styles: readonly Style[], isWorld = false): string => {
  const { all, reading, loud } = facts.styles
  return [common(facts, [...all, reading, loud, ...styles], isWorld), wording(facts), openingStyle(facts), ...painted(facts).map(p => worn(facts, p)), drawingStyle(facts), colophonStyle(facts)].join('\n')
}

export const sheetOf = (rules: readonly string[], body: readonly string[]): string => `<style>\n${rules.filter(Boolean).join('\n')}\n</style>\n<main>\n${body.filter(Boolean).join('\n')}\n</main>\n`
export const oneSheet = (facts: Facts, styles: readonly Style[], own: string, body: readonly string[]): string => sheetOf([otherSide(facts), smallest(facts), rulesFor(facts, styles), own], body)
