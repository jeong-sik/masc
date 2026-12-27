// Animations that are asked for by a name that no @keyframes has. Nothing moves
// by such a name, and nothing else on the page tells of it.
import type { Inside } from './inside.ts'

export interface Unmoved {
  readonly name: string
  /** An element that asks for it, or the selector of a rule that waits for a state such as hover. */
  readonly at: string
}

/** Runs inside the page. */
export function readUnmoved({ placeOf }: Inside): Unmoved[] {
  const LONG = 60, asked = new Map<string, string>(), known = new Set(['none', 'inherit', 'initial', 'unset', 'revert', 'revert-layer'])
  const ask = (names: string, at: () => string) => { for (const name of names.split(', ')) if (name && !asked.has(name)) asked.set(name, at()) }
  // Of an element the browser tells what it comes to, with what stands in a var() put in.
  for (const e of document.querySelectorAll('html, body, body *')) for (const part of [null, '::before', '::after']) ask(getComputedStyle(e, part).animationName, () => placeOf(e))
  const walk = (rules: CSSRuleList): void => {
    for (const rule of rules) {
      if (rule instanceof CSSKeyframesRule) { known.add(CSS.escape(rule.name)); continue }
      // One that asks by a var() names nothing itself.
      if (rule instanceof CSSStyleRule && !rule.style.animationName.includes('(')) ask(rule.style.animationName, () => rule.selectorText.slice(0, LONG))
      if ('cssRules' in rule) walk((rule as CSSGroupingRule).cssRules)
    }
  }
  // One with an address was refused, so it has no rules to read.
  for (const sheet of document.styleSheets) if (!sheet.href) walk(sheet.cssRules)
  return [...asked].filter(([name]) => !known.has(name)).map(([name, at]) => ({ name, at }))
}
