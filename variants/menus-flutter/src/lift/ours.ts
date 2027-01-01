// Files that this engine wrote. In those of tokens, what the format has no
// words for stands under a key of our own: how a length grows, in which unit it
// is, what makes it, and the names with their full stops.
import { OURS } from '../carry/tokens.ts'
import { cssName } from '../css.ts'
import type { Value } from '../expression.ts'
import { type Branch, isBranch, isList, type Json, type Tokens, under, wordsUnder } from './dtcg.ts'
import { OWN, same } from './value.ts'

/** What went out for people and for Tailwind says less than the lines that it was made of. */
export const MADE_HERE = 'Design Studio wrote this file itself. The foundation.txt beside it has the lines as they were written, with every reason and promise, so take that text for the foundation. Where it is gone, import the DESIGN.md or the foundation.css that came with it'

/** What is said of the promises where a file of ours has none in it. */
export const UNKEPT = 'This file does not say them. Where the foundation had lines that begin with keep, they stand in foundation.txt and DESIGN.md beside it.'

export interface Ours {
  readonly about: string | undefined
  /** The screens that its lengths grow between, as a line of a foundation says them. */
  readonly screen: string | undefined
  /** By a name as CSS has it, the name as the foundation has it. */
  readonly names: ReadonlyMap<string, string>
  /** Such as contrast(ink, paper) >= 7, each with its reason. */
  readonly promises: readonly string[] | undefined
}

const oursIn = (extensions: Branch): Branch | undefined => { const ours = under(extensions, OURS); return isBranch(ours) ? ours : undefined }
const textsIn = (json: Json | undefined): string[] | undefined => (isList(json) ? json.filter(one => typeof one === 'string') : undefined)
const numberUnder = (branch: Branch, name: string) => { const is = under(branch, name); return typeof is === 'number' ? is : undefined }

/** What the head of such a file says. Undefined for the file of somebody else. */
export function oursOf(document: Branch): Ours | undefined {
  const extensions = under(document, '$extensions'), ours = isBranch(extensions) ? oursIn(extensions) : undefined
  if (!ours) return undefined
  const screens = under(ours, 'screens'), names = under(ours, 'names'), promises = under(ours, 'promises')
  const [narrow, wide] = isBranch(screens) ? [numberUnder(screens, 'narrowest'), numberUnder(screens, 'widest')] : []
  return {
    // It begins with the name that the foundation had.
    about: /^[^:]+: (.*)$/s.exec(wordsUnder(document, '$description') ?? '')?.[1],
    screen: narrow === undefined || wide === undefined ? undefined : `${narrow}px..${wide}px`,
    names: new Map((textsIn(names) ?? []).map(name => [cssName(name), name] as const)),
    promises: textsIn(promises),
  }
}

/** The tokens as they are in the dark, where they say so themselves. */
export function byNight(tokens: Tokens): Tokens | undefined {
  const all = new Map([...tokens.all].map(([key, token]) => {
    const dark = under(oursIn(token.beside) ?? {}, 'dark'), value = isBranch(dark) ? under(dark, '$value') : undefined
    if (!isBranch(dark) || value === undefined) return [key, token] as const
    const beside = under(dark, '$extensions')
    return [key, { ...token, type: wordsUnder(dark, '$type'), value, beside: isBranch(beside) ? beside : {} }] as const
  }))
  return [...all].some(([key, token]) => token !== tokens.all.get(key)) ? { ...tokens, all } : undefined
}

/** The relation that made a value, as its foundation wrote it. */
export const madeBeside = (extensions: Branch): string | undefined => wordsUnder(oursIn(extensions) ?? {}, 'made')
/** A list of fonts with whether they keep their own measures. All others that went out from here are levelled. */
export const measured = (value: Value, extensions: Branch): Value => (value.kind === 'face' ? { ...value, own: under(oursIn(extensions) ?? {}, 'own') === true } : value)
const isRange = (value: Value): boolean => value.kind === 'number' && value.narrow !== value.wide
/** A value with its own unit, and with how it grows. Where another tool has changed the value since, it is the value that holds. */
export function widened(value: Value, extensions: Branch): Value {
  const ours = oursIn(extensions)
  if (value.kind !== 'number' || !ours) return value
  const unit = OWN.find(u => u !== '' && u === under(ours, 'unit')) ?? value.unit, narrow = numberUnder(ours, 'narrowest'), wide = numberUnder(ours, 'widest')
  return narrow !== undefined && wide !== undefined && same({ ...value, narrow: wide, wide }, value) ? { ...value, unit, narrow, wide } : { ...value, unit }
}
/** Whether it says how a value grew that is another one now. */
export const grewBefore = (value: Value, extensions: Branch): boolean => numberUnder(oursIn(extensions) ?? {}, 'narrowest') !== undefined && !isRange(value)
