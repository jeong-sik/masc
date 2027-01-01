// Reads a document of the Design Tokens Format Module 2025.10,
// https://www.designtokens.org/tr/2025.10/format/: its groups, what one of them
// takes over from another, and where a reference points to.
import { refuse } from '../expression.ts'

export type Json = null | boolean | number | string | readonly Json[] | Branch
export interface Branch { readonly [name: string]: Json }
export const isList = (json: Json | undefined): json is readonly Json[] => Array.isArray(json)
export const isBranch = (json: Json | undefined): json is Branch => typeof json === 'object' && json !== null && !isList(json)
/** What stands under a name, and not what every object of the language has under it. */
export const under = (branch: Branch, name: string): Json | undefined => (Object.hasOwn(branch, name) ? branch[name] : undefined)
export const wordsUnder = (branch: Branch, name: string): string | undefined => { const is = under(branch, name); return typeof is === 'string' ? is : undefined }

export interface Token {
  /** Its name after those of the groups around it. */
  readonly path: readonly string[]
  /** What it says itself to be. */
  readonly type: string | undefined
  /** What the groups around it say of all that they hold. */
  readonly around: string | undefined
  readonly value: Json
  readonly note: string | undefined
  readonly deprecated: boolean
  /** What tools have written beside it, each under a key of its own. */
  readonly beside: Branch
}
export interface Tokens {
  /** By path, with a full stop between its names. */
  readonly all: ReadonlyMap<string, Token>
  /** What stands among the groups and is none, and no token either, or stands inside of a token. */
  readonly strays: readonly string[]
  /** Groups that are described. */
  readonly described: readonly string[]
}

/** Far more than a file of tokens needs. Groups that hold each other would have no end. */
export const DEEPEST = 40
const MOST = 20_000
const ENDLESS = `its groups go more than ${DEEPEST} deep, as they do where a group takes over one that is around it`

export function documentOf(text: string): Branch {
  let json: Json
  try { json = JSON.parse(text) } catch (problem) { return refuse(`this is no JSON, so nothing was read: ${problem instanceof Error ? problem.message : String(problem)}`) }
  if (!isBranch(json)) return refuse('a file of tokens is one object in JSON, which holds groups and tokens by their names')
  const inside = (one: Json): readonly Json[] => (isList(one) ? one : isBranch(one) ? Object.values(one) : [])
  let level: readonly Json[] = [json]
  for (let depth = 0; level.length; depth++) { if (depth > DEEPEST) return refuse(ENDLESS); level = level.flatMap(inside) }
  return json
}

const decoded = (text: string) => { try { return decodeURIComponent(text) } catch { return text } }
/** Where a reference leads, name by name: `{a.b}` to a token, `{"$ref": "#/a/b/$value/x"}` to any place. Undefined for what is no reference. */
export function pointed(json: Json | undefined): readonly string[] | undefined {
  if (typeof json === 'string') return /^\s*\{([^{}]+)\}\s*$/.exec(json)?.[1]?.split('.')
  const to = isBranch(json) ? wordsUnder(json, '$ref') : undefined
  if (to === undefined) return undefined
  // One that leads out of the document leads to nothing here.
  return to.startsWith('#/') ? to.slice(2).split('/').map(name => decoded(name).replaceAll('~1', '/').replaceAll('~0', '~')) : [to]
}

const isGroup = (json: Json | undefined): json is Branch => isBranch(json) && !Object.hasOwn(json, '$value') && !Object.hasOwn(json, '$ref')
/** Two groups as one. What the second says holds, and a token is taken whole. */
export function merged(one: Branch, other: Branch): Branch {
  const all = new Map(Object.entries(one))
  for (const [name, json] of Object.entries(other)) { const before = all.get(name); all.set(name, !name.startsWith('$') && isGroup(before) && isGroup(json) ? merged(before, json) : json) }
  return Object.fromEntries(all)
}

export function tokensOf(document: Branch): Tokens {
  const at = (path: readonly string[], trail: readonly string[]): Json | undefined => {
    let one: Json | undefined = document
    for (const name of path) one = isBranch(one) ? under(opened(one, trail).holds, name) : undefined
    return one
  }
  /** A token, or a group with what it takes over from another. What it says itself holds. */
  const opened = (json: Branch, trail: readonly string[]): { readonly isToken: boolean; readonly holds: Branch } => {
    if (Object.hasOwn(json, '$value')) return { isToken: true, holds: json }
    const { $extends, $ref, ...own } = json, from = pointed($extends) ?? pointed(typeof $extends === 'string' ? { $ref: $extends } : json)
    if (!from) return { isToken: false, holds: json }
    const alias = { isToken: true, holds: { ...own, $value: { $ref: $ref ?? null } } }
    if (from.includes('$value')) return alias
    const key = from.join('.')
    if (trail.includes(key)) return refuse(`these groups take over each other in a circle: ${trail.join(', ')}`)
    const base = at(from, [...trail, key])
    if (!isBranch(base)) return $extends === undefined ? alias : refuse(`${key} is not in this file, and a group takes it over`)
    const { isToken, holds } = opened(base, [...trail, key])
    return !isToken ? { isToken, holds: merged(holds, own) } : $extends === undefined ? alias : refuse(`${key} is a token, and a group cannot take it over`)
  }

  const all = new Map<string, Token>(), strays: string[] = [], described: string[] = []
  const left: { readonly json: Branch; readonly path: readonly string[]; readonly around: string | undefined; readonly old: boolean }[] = [{ json: document, path: [], around: undefined, old: false }]
  let seen = 0
  for (let one = left.pop(); one; one = left.pop()) {
    if (++seen > MOST) return refuse(`it holds more than ${MOST} groups and tokens`)
    const { path } = one, { isToken, holds } = opened(one.json, []), key = path.join('.'), mark = under(holds, '$deprecated'), old = mark === undefined ? one.old : mark !== false
    const type = wordsUnder(holds, '$type'), note = wordsUnder(holds, '$description')
    if (isToken) {
      const beside = under(holds, '$extensions')
      strays.push(...Object.keys(holds).filter(name => !name.startsWith('$')).map(name => `${key}.${name}`))
      all.set(key, { path, type, around: one.around, value: under(holds, '$value') ?? null, note, deprecated: old, beside: isBranch(beside) ? beside : {} })
      continue
    }
    if (path.length > DEEPEST) return refuse(ENDLESS)
    if (note && path.length) described.push(key)
    for (const [name, json] of Object.entries(holds).toReversed()) {
      if (name.startsWith('$') && name !== '$root') continue
      if (isBranch(json)) left.push({ json, path: [...path, name], around: type ?? one.around, old })
      else strays.push([...path, name].join('.'))
    }
  }
  return { all, strays, described }
}

/** The token that a reference leads to, and the names after it that lead into its value. */
export function targetOf({ all }: Tokens, path: readonly string[]): { readonly token: Token; readonly within: readonly string[] } | undefined {
  const end = path.indexOf('$value'), token = all.get((end < 0 ? path : path.slice(0, end)).join('.'))
  return token && { token, within: end < 0 ? [] : path.slice(end + 1) }
}
