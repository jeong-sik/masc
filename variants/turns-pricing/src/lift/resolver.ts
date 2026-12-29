// One document of tokens out of many, after the Design Tokens Resolver Module
// 2025.10, https://www.designtokens.org/tr/2025.10/resolver/: sets that always
// hold, and modifiers, such as a theme, of which one context holds at a time.
import { refuse } from '../expression.ts'
import { type Branch, isBranch, isList, type Json, merged, pointed, under, wordsUnder } from './dtcg.ts'
import { DARK, LIGHT } from './themes.ts'

export interface Resolved {
  readonly light: Branch
  /** None where no context is called dark. */
  readonly dark: Branch | undefined
  /** Contexts that are neither. */
  readonly left: readonly string[]
  /** Files that it names. Only what stands in this one is here. */
  readonly files: readonly string[]
}

const ORDER = 'resolutionOrder'
export const isResolver = (document: Branch): boolean => Object.hasOwn(document, ORDER)

/** Of several contexts the one that is called so, and by the shortest name: dark, and not dark-high-contrast. */
const calledSo = (names: readonly string[], word: RegExp) => names.filter(name => word.test(name)).sort((a, b) => a.length - b.length)[0]

export function resolvedIn(document: Branch): Resolved {
  const files = new Set<string>(), left: string[] = []
  const list = (json: Json | undefined, what: string): readonly Json[] => (isList(json) ? json : refuse(`${what} has to be a list`))
  /** What stands in the place of a reference. What is written beside it goes before. */
  const followed = (json: Json, trail: readonly string[] = []): Branch => {
    if (!isBranch(json)) return refuse(`${JSON.stringify(json).slice(0, 40)} stands where tokens or a reference to them should`)
    const path = pointed(json)
    if (!path) return json
    const { $ref, ...own } = json, address = String($ref)
    if (trail.includes(address)) return refuse(`these references lead to each other in a circle: ${trail.join(', ')}`)
    if (!address.startsWith('#/')) { files.add(address); return own }
    const target = path.reduce<Json | undefined>((one, name) => (isBranch(one) ? under(one, name) : isList(one) ? one[Number(name)] : undefined), document)
    return target === undefined ? refuse(`${address} leads to nothing in this file`) : { ...followed(target, [...trail, address]), ...own }
  }
  const known = new Map<Json, Branch>(), open = new Set<Json>()
  /** Tokens, or what the sources of a set come to together. */
  const treeOf = (json: Json): Branch => {
    const before = known.get(json)
    if (before) return before
    if (open.has(json)) return refuse('its sets hold each other in a circle')
    open.add(json)
    const one = followed(json), sources = under(one, 'sources'), tree = isList(sources) ? together(sources) : one
    open.delete(json)
    known.set(json, tree)
    return tree
  }
  const together = (all: readonly Json[]): Branch => all.reduce<Branch>((tree, one) => merged(tree, treeOf(one)), {})

  const steps = list(under(document, ORDER), ORDER).map((item, i) => {
    const one = followed(item), contexts = under(one, 'contexts'), name = wordsUnder(one, 'name') ?? pointed(item)?.at(-1) ?? `${ORDER} ${i + 1}`
    if (!isBranch(contexts)) { const tree = treeOf(item); return { light: tree, dark: tree, isTheme: false } }
    const names = Object.keys(contexts), night = calledSo(names, DARK), day = (night && calledSo(names.filter(n => n !== night), LIGHT)) ?? wordsUnder(one, 'default') ?? names[0]
    if (day === undefined || !names.includes(day)) return refuse(`${name} has no context called ${day ?? 'anything'}`)
    left.push(...names.filter(n => n !== day && n !== night).map(n => `${name}: ${n}`))
    const tree = (context: string) => together(list(under(contexts, context), `${name}, ${context},`)), light = tree(day)
    return { light, dark: night === undefined || night === day ? light : tree(night), isTheme: night !== undefined && night !== day }
  })
  const whole = (side: 'light' | 'dark') => steps.reduce<Branch>((tree, step) => merged(tree, step[side]), {})
  return { light: whole('light'), dark: steps.some(s => s.isTheme) ? whole('dark') : undefined, left, files: [...files] }
}
