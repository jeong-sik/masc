// What an author does against a rule, knowing it, stands in the page:
// data-meant="contrast: why". It holds for the element and all inside it.
import { type Check, CHECKS } from './checks.ts'

const KINDS = new Map(CHECKS.map(({ check, kind }) => [check, kind]))
const KNOWN = new Set<string>([...KINDS.values(), 'brief', 'a11y'])

/** The kinds that a text names, and why. Undefined where it names none that there is, or no reason. */
export function meantIn(text: string): { readonly kinds: readonly string[]; readonly why: string } | undefined {
  const [, names = '', why = ''] = /^([\w.\s,]+):\s*(\S[^]*)$/.exec(text) ?? [], kinds = names.toLowerCase().split(/[\s,]+/).filter(Boolean)
  return kinds.length && kinds.every(kind => KNOWN.has(kind)) ? { kinds, why: why.trim() } : undefined
}

/** Why a check may find something here, by the texts that hold for the place, the nearest first. */
export const whyMeant = (check: Check, texts: readonly string[] = []): string | undefined => texts.map(meantIn).find(m => m?.kinds.includes(KINDS.get(check)!))?.why
