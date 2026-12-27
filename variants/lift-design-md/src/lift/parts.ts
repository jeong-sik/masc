// The values of design tokens: which of them a line of a foundation can hold,
// what each is for, and how CSS writes it.
import { refuse } from '../expression.ts'
import type { Sort } from './decides.ts'
import { type Branch, DEEPEST, isBranch, isList, type Json, pointed, targetOf, type Token, type Tokens, under } from './dtcg.ts'
import { namedAfter } from './kept.ts'
import { GENERIC, tried } from './value.ts'

/** One value of a token. */
export interface Part {
  readonly token: Token
  /** What it is called after its token, such as size. None where it is all that the token holds. */
  readonly end: string | undefined
  /** What it can be for, the likeliest first. */
  readonly sorts: readonly [Sort, ...Sort[]]
  /** As it is written, which can be by references. */
  readonly json: Json
  /** The key of the part that it says, and nothing more. */
  readonly of: string | undefined
  /** What tools have written beside the value itself, which can be the one of another token. */
  readonly beside: Branch
}
export const pathOf = ({ path }: Token): string => path.join('.')
/** Names can have anything in them but the end of a line. */
export const keyOf = (token: Token, end?: string): string => (end === undefined ? pathOf(token) : `${pathOf(token)}\n${end}`)

/** The types of one value, and what it is for where nothing tells it closer. */
const SINGLE: ReadonlyMap<string, Sort> = new Map([['color', 'colour'], ['dimension', 'space'], ['fontFamily', 'face'], ['fontWeight', 'weight'], ['duration', 'time'], ['cubicBezier', 'curve'], ['number', 'ratio'], ['shadow', 'shadow']])
type Several = ReadonlyMap<string, readonly [end: string, sort: Sort]>
/** Those of several, and the end of the name that each gets in a line of its own. */
const SEVERAL: ReadonlyMap<string, Several> = new Map<string, Several>([
  ['typography', new Map([['fontFamily', ['face', 'face']], ['fontSize', ['size', 'size']], ['fontWeight', ['weight', 'weight']], ['lineHeight', ['lead', 'lead']], ['letterSpacing', ['track', 'track']]])],
  ['border', new Map([['color', ['colour', 'colour']], ['width', ['width', 'line']]])],
  ['transition', new Map([['duration', ['time', 'time']], ['timingFunction', ['curve', 'curve']], ['delay', ['delay', 'time']]])],
])

const UNTYPED = 'they have no $type, and the format leaves it to nobody to guess one'
export const OTHER = 'their value is not of the kind that they are for'
const PIECE = 'a foundation has no words for this part of them'
const CIRCLE = 'they are made of each other in a circle, or by way of too many others'
const MISSING = 'they are made of tokens that are not in this file'
const WORDLESS: ReadonlyMap<string, string> = new Map([['gradient', 'a foundation has no gradients'], ['strokeStyle', 'a foundation has no styles of lines']])

/** Hears of what no line can hold, and why. */
export type Leave = (what: string, why: string) => void
/** The values of all tokens. */
export interface Parts {
  /** By their keys, in the order of the file. */
  readonly all: ReadonlyMap<string, Part>
  /** What references lead to, and is not there. */
  readonly missing: ReadonlySet<string>
  /** The token that a value says, and nothing more. */
  whole(json: Json): Token | undefined
  /** A value as CSS writes it, with what its references lead to in their place. Refused where that cannot be told. */
  css(sort: Sort, json: Json): string
}

export function partsOf(tokens: Tokens, leave: Leave): Parts {
  const missing = new Set<string>(), known = new Map<Token, Json>()
  const whole = (json: Json): Token | undefined => { const path = pointed(json), target = path && targetOf(tokens, path); return target?.within.length === 0 ? target.token : undefined }
  /** A token, the one that it says, and so on. */
  const chain = (token: Token): readonly [Token, ...Token[]] => {
    const all: [Token, ...Token[]] = [token], seen = new Set<Token>(all)
    for (let next = whole(token.value); next && !seen.has(next) && all.length <= DEEPEST; next = whole(next.value)) { all.push(next); seen.add(next) }
    return all
  }
  const typeOf = (token: Token) => { const all = chain(token); return all.find(t => t.type)?.type ?? all.findLast(t => t.around)?.around }

  /** The key of the part that a value says, and nothing more: that of a whole token, or of one value of several. */
  const said = (json: Json): string | undefined => {
    const path = pointed(json), target = path && targetOf(tokens, path), [key, ...deeper] = target?.within ?? []
    if (!target || deeper.length) return undefined
    const end = key === undefined ? undefined : SEVERAL.get(typeOf(target.token) ?? '')?.get(key)?.[0]
    return key === undefined || end !== undefined ? keyOf(target.token, end) : undefined
  }

  const plain = (json: Json, trail: readonly Token[] = []): Json => {
    const path = pointed(json)
    if (!path) return isList(json) ? json.map(one => plain(one, trail)) : isBranch(json) ? Object.fromEntries(Object.entries(json).map(([name, one]) => [name, plain(one, trail)])) : json
    const target = targetOf(tokens, path)
    if (!target) { missing.add(path.join('.')); return refuse(MISSING) }
    const { token, within } = target
    if (trail.includes(token) || trail.length > DEEPEST) return refuse(CIRCLE)
    const value = known.get(token) ?? plain(token.value, [...trail, token])
    known.set(token, value)
    return within.reduce<Json>((one, name) => (isList(one) ? one[Number(name)] : isBranch(one) ? under(one, name) : undefined) ?? refuse(MISSING), value)
  }

  const single = (token: Token, sort: Sort): Part => { const [, same, ...more] = chain(token); return { token, end: undefined, sorts: [sort], json: token.value, of: said(token.value), beside: (more.at(-1) ?? same ?? token).beside } }
  /** The parts of a token of several values, each with the one that it is said by. */
  const divided = (token: Token, several: Several): Part[] => {
    const name = pathOf(token), [, same, ...more] = chain(token), { value } = more.at(-1) ?? same ?? token
    const why = isBranch(value) && !pointed(value) ? undefined : tried(() => plain(value)).why ?? OTHER
    if (!isBranch(value) || why !== undefined) { leave(name, why ?? OTHER); return [] }
    for (const [key, json] of Object.entries(value)) if (!several.has(key) && json !== 'solid') leave(`${name}.${key}`, PIECE)
    return [...several].flatMap(([key, [end, sort]]): Part[] => {
      const json = under(value, key)
      return json === undefined ? [] : [{ token, end, sorts: [sort], json, of: same ? keyOf(same, end) : said(json), beside: {} }]
    })
  }
  const all = [...tokens.all.values()].flatMap((token): Part[] => {
    const type = typeOf(token), one = type === undefined ? undefined : SINGLE.get(type), several = type === undefined ? undefined : SEVERAL.get(type)
    if (one) return [single(token, one)]
    if (several) return divided(token, several)
    // One that only says another has the type of that one, which has to be there.
    leave(pathOf(token), type === undefined ? tried(() => plain(token.value)).why ?? UNTYPED : WORDLESS.get(type) ?? `the format has no type ${type}`)
    return []
  })

  // What a length is for is told by the values that it is a part of, then by its name.
  const used = new Map<Token, Sort>()
  for (const { end, json, sorts: [sort] } of all) { const first = end === undefined ? undefined : whole(json); if (first) for (const token of chain(first)) if (!used.has(token)) used.set(token, sort) }
  const closer = (part: Part): Part => {
    const { token, end, sorts: [usual] } = part
    if (end !== undefined || (usual !== 'space' && usual !== 'ratio')) return part
    const [first = usual, ...more] = new Set([used.get(token) ?? [], namedAfter(token.path.join('-')), usual].flat())
    return { ...part, sorts: [first, ...more] }
  }
  return { all: new Map(all.map(part => [keyOf(part.token, part.end), closer(part)])), missing, whole, css: (sort, json) => cssOf(sort, plain(json)) ?? refuse(OTHER) }
}

// -- CSS. --

const WEIGHTS: ReadonlyMap<string, number> = new Map(Object.entries({
  thin: 100, hairline: 100, 'extra-light': 200, 'ultra-light': 200, light: 300, normal: 400, regular: 400, book: 400, medium: 500, 'semi-bold': 600, 'demi-bold': 600,
  bold: 700, 'extra-bold': 800, 'ultra-bold': 800, black: 900, heavy: 900, 'extra-black': 950, 'ultra-black': 950,
}))
/** One name of a font, or several of them as CSS lists them, which some files have. */
const familyOf = (name: string) => (name.includes(',') || GENERIC.has(name) ? name : `"${name.replace(/["\\]/g, '')}"`)

function cssOf(sort: Sort, json: Json): string | undefined {
  if (typeof json === 'number') return String(json)
  // Before 2025.10 the format had its colours and lengths as CSS writes them.
  if (typeof json === 'string') return sort === 'face' ? familyOf(json) : sort === 'weight' ? String(WEIGHTS.get(json) ?? json) : json
  if (isList(json)) {
    // A reference among names can lead to a list of them.
    if (sort === 'face') { const names = json.flatMap((one): readonly Json[] => (isList(one) ? one : [one])); return names.length && names.every(n => typeof n === 'string') ? names.map(familyOf).join(', ') : undefined }
    if (sort === 'curve') return json.every(n => typeof n === 'number') ? `cubic-bezier(${json.join(', ')})` : undefined
    const layers = sort === 'shadow' ? json.map(layer => (isList(layer) ? undefined : cssOf(sort, layer))) : []
    return layers.length && layers.every(l => l !== undefined) ? layers.join(', ') : undefined
  }
  if (!isBranch(json)) return undefined
  if (sort === 'colour') return colourOf(json)
  if (sort !== 'shadow') return typeof json['value'] === 'number' && typeof json['unit'] === 'string' ? `${json['value']}${json['unit']}` : undefined
  const { offsetX, offsetY, blur, spread = 0, color, inset, ...others } = json, [other] = Object.keys(others)
  if (other !== undefined) return refuse(`a shadow in this format says nothing of ${other}`)
  const all = [cssOf('space', offsetX ?? null), cssOf('space', offsetY ?? null), cssOf('space', blur ?? 0), cssOf('space', spread), cssOf('colour', color ?? null)]
  return all.every(part => part !== undefined) ? `${inset === true ? 'inset ' : ''}${all.join(' ')}` : undefined
}

/** https://www.designtokens.org/tr/2025.10/color/ has the names of spaces from CSS, and leaves out the signs for percent. */
function colourOf({ colorSpace: space, components, alpha = 1 }: { readonly [name: string]: Json }): string | undefined {
  if (typeof space !== 'string' || typeof alpha !== 'number' || !isList(components) || components.length !== 3) return undefined
  const [a, b, c] = components.map(part => (typeof part === 'number' || part === 'none' ? part : undefined)), share = (part: number | 'none') => (part === 'none' ? part : `${part}%`)
  if (a === undefined || b === undefined || c === undefined) return undefined
  switch (space) {
    case 'hsl': case 'hwb': return `${space}(${a} ${share(b)} ${share(c)} / ${alpha})`
    case 'lab': case 'lch': case 'oklab': case 'oklch': return `${space}(${a} ${b} ${c} / ${alpha})`
    default: return `color(${space} ${a} ${b} ${c} / ${alpha})`
  }
}
