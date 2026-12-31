// The style sheet of what people gave by hand. It stands in the text of the
// elements that it speaks of, in a layer whose rules win over all others there,
// so what the author of the page wrote stays as it was and can be read.
import type { Widths } from '../protocol.ts'
import { declarations } from '../syntax.ts'
import type { Said } from './said.ts'

/** Stands on that sheet, and on an element with the names of its rules there. */
export const BY_HAND = 'data-by-hand'
// Of declarations that are important, those in a layer win over those in none.
const LAYER = '@layer by-hand'

const NAMED = new RegExp(`^\\[${BY_HAND}~="([^"]*)"\\]`)
const FROM = /^\(width >= ([\d.]+)px\)$/, BELOW = /^\(width < ([\d.]+)px\)$/, AND = ' and '
/** The screens that a rule is for, as a condition of CSS. */
export const mediaOf = ({ from, below }: Widths): string => `@media ${[...(from === undefined ? [] : [`(width >= ${from}px)`]), ...(below === undefined ? [] : [`(width < ${below}px)`])].join(AND)}`
/** Whether such a condition holds at a width. Of any other nobody here can tell. */
const holdsAt = (media: string, width: number): boolean => media.replace(/^@media /, '').split(AND).every(one => {
  const from = FROM.exec(one)?.[1], below = BELOW.exec(one)?.[1]
  return from === undefined ? below !== undefined && width < Number(below) : width >= Number(from)
})

interface Rule { readonly under: readonly string[]; readonly selector: string; readonly sets: ReadonlyMap<string, string> }

function rulesOf(css: string): Rule[] {
  const rules = new Map<string, { readonly under: readonly string[]; readonly selector: string; readonly sets: Map<string, string> }>()
  for (const { property, value, important, selectors, within } of declarations(css, 'sheet')) {
    const under = within.filter(one => one !== LAYER), selector = selectors.join(' '), key = JSON.stringify([under, selector]), rule = rules.get(key) ?? { under, selector, sets: new Map<string, string>() }
    rules.set(key, rule)
    // Said twice, it counts where it stands last.
    rule.sets.delete(property)
    rule.sets.set(property, `${css.slice(value.from, value.to)}${important ? ' !important' : ''}`)
  }
  return [...rules.values()]
}

const inCss = ({ under, selector, sets }: Rule): string =>
  `${under.map(one => `${one} { `).join('')}${selector} { ${[...sets].map(([property, value]) => `${property}: ${value};`).join(' ')} }${' }'.repeat(under.length)}`

/** Rules for all screens come before those for some widths, which have the last word there. */
function inSheet(rules: readonly Rule[]): string {
  const written = [...rules.filter(rule => !rule.under.length), ...rules.filter(rule => rule.under.length)].filter(rule => rule.sets.size)
  return `\n${LAYER} {\n${written.map(rule => `  ${inCss(rule)}\n`).join('')}}\n`
}

const nameOf = ({ selector }: Rule): string | undefined => NAMED.exec(selector)?.[1]
const isFor = (names: readonly string[], rule: Rule): boolean | undefined => { const name = nameOf(rule); return name === undefined ? undefined : names.includes(name) }
/** The names that a sheet has rules for. */
export const saidFor = (css: string): string[] => rulesOf(css).flatMap(rule => nameOf(rule) ?? [])
/** The sheet without what was said for elements that are gone. `names` are those that elements have. */
export const withoutGone = (css: string, names: readonly string[]): string => inSheet(rulesOf(css).filter(rule => isFor(names, rule) ?? true))
/** The sheet with all that `sheets` say for these names said for a selector as well. */
export const withCopied = (css: string, sheets: string, names: readonly string[], selector: string): string =>
  inSheet([...rulesOf(css), ...rulesOf(sheets).filter(rule => isFor(names, rule)).map(rule => ({ ...rule, selector }))])

/**
 * The sheet with this said for a selector: for all screens, or for some widths
 * `only`. What was said for the widths of others stays, but not where it would
 * hide from the person at `width` what they just did for all.
 */
export function withSaid(css: string, selector: string, said: Said, only: Widths | undefined, width: number): string {
  const under = only ? [mediaOf(only)] : [], isIts = (rule: Rule) => rule.selector === selector && rule.under.join() === under.join(), now = Object.entries(said)
  const all = rulesOf(css)
  const left = (rule: Rule): Rule => ({ ...rule, sets: new Map([...rule.sets].filter(([property]) => !Object.hasOwn(said, property))) })
  const its: Rule = { under, selector, sets: new Map([...left(all.find(isIts) ?? { under, selector, sets: new Map() }).sets, ...now.flatMap(([property, value]) => (value === undefined ? [] : [[property, `${value} !important`] as const]))]) }
  // Of two that meet at some width, the one that was said last wins. What is said for all screens has nothing to meet, and stays in its place.
  const others = all.filter(rule => !isIts(rule)).map(rule => (!only && rule.selector === selector && rule.under.every(one => holdsAt(one, width)) ? left(rule) : rule))
  const place = only ? others.length : all.findIndex(isIts)
  return inSheet(place < 0 ? [...others, its] : others.toSpliced(place, 0, its))
}
