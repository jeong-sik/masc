// Reads CSS as text with places, after CSS Syntax 3, so that a value can be
// changed where it stands and every other letter stays as it was.

export interface Span { readonly from: number; readonly to: number }

/** A word of a value, or a bracket with what stands in it. */
export type Term = Span & (
  | { readonly kind: 'word' | 'hash' | 'string' | 'url' | 'mark'; readonly text: string }
  | { readonly kind: 'number'; readonly value: number; /** In small letters. Empty where there is none. */ readonly unit: string }
  | { readonly kind: 'call'; /** In small letters. */ readonly name: string; readonly inside: readonly Term[] }
  | { readonly kind: 'block'; readonly open: string; readonly inside: readonly Term[] })

export interface Declaration extends Span {
  /** In small letters, but a custom property as it is written. */
  readonly property: string
  /** What stands after the colon, without `!important`. */
  readonly value: Span
  readonly terms: readonly Term[]
  readonly important: boolean
  /** The selectors around it, the outermost first. */
  readonly selectors: readonly string[]
  /** The rules around it that begin with @, such as `@media (width < 900px)`. */
  readonly within: readonly string[]
}

/** A letter by its number takes one blank after it along, as in `\31 0`. */
const ESCAPED = String.raw`\\(?:[\da-f]{1,6}\s?|[^\n])`
const LETTER = String.raw`[\w\u{80}-\u{10ffff}-]|${ESCAPED}`
const NAME = String.raw`(?:--|-?(?:[a-z_\u{80}-\u{10ffff}]|${ESCAPED}))(?:${LETTER})*`
const NUMBER = String.raw`[+-]?(?:\d*\.)?\d+(?:e[+-]?\d+)?`
/** In the order that they are tried. What is open at the end of the text ends there. */
const KINDS = [
  ['space', String.raw`(?:\s|/\*[^]*?(?:\*/|$))+`],
  // Its plain letters are taken in one go, since each go takes some of the room that an expression has, and a string can hold a whole photograph.
  ['string', String.raw`"(?:[^"\\\n]+|\\[^])*"?|'(?:[^'\\\n]+|\\[^])*'?`],
  ['url', String.raw`url\(\s*(?!["'\s])[^)]*\)?`],
  ['number', `${NUMBER}(?:%|${NAME})?`],
  ['at', `@${NAME}`],
  ['hash', `#(?:${LETTER})+`],
  ['call', String.raw`${NAME}\(`],
  ['word', NAME],
  ['mark', '[^]'],
] as const
const TOKEN = new RegExp(KINDS.map(([kind, is]) => `(?<${kind}>${is})`).join('|'), 'giu'), PARTS = new RegExp(`^(${NUMBER})(.*)$`, 'isu')

type Token = Span & { readonly kind: (typeof KINDS)[number][0]; readonly text: string }
const tokensOf = (css: string): Token[] =>
  [...css.matchAll(TOKEN)].map(m => ({ kind: KINDS.find(([kind]) => m.groups?.[kind] !== undefined)?.[0] ?? 'mark', text: m[0], from: m.index, to: m.index + m[0].length }))

const CLOSES: Readonly<Record<string, string>> = { '(': ')', '[': ']', '{': '}' }
/** What ends the bracket that this token opens, if it opens one. */
const closes = ({ kind, text }: Token): string | undefined => (kind === 'call' ? ')' : kind === 'mark' ? CLOSES[text] : undefined)

/** Tokens as they lie inside each other. By a list, since brackets can nest deeper than a function can call itself. */
function nested(tokens: readonly Token[]): Term[] {
  const open: { readonly by: Token; readonly before: Term[] }[] = []
  let terms: Term[] = [], end = 0
  const close = () => {
    const last = open.pop()
    if (!last) return
    const { by: { kind, text, from }, before } = last
    before.push(kind === 'call' ? { kind, name: text.slice(0, -1).toLowerCase(), inside: terms, from, to: end } : { kind: 'block', open: text, inside: terms, from, to: end })
    terms = before
  }
  for (const token of tokens) {
    const { kind, text, from, to } = token, last = open.at(-1)
    end = to
    if (closes(token)) { open.push({ by: token, before: terms }); terms = [] }
    else if (kind === 'mark' && last && text === closes(last.by)) close()
    else if (kind === 'number') { const [, value = '', unit = ''] = PARTS.exec(text) ?? []; terms.push({ kind, value: Number(value), unit: unit.toLowerCase(), from, to }) }
    else if (kind !== 'space' && kind !== 'call') terms.push({ kind: kind === 'at' ? 'word' : kind, text, from, to })
  }
  while (open.length) close()
  return terms
}

/** What is still to come of a comment, a string or an address that the end of the text cuts short. */
function restOf({ kind, text }: Token): string {
  if (kind === 'space') return text.replace(/\/\*[^]*?\*\//g, '').includes('/*') ? '*/' : ''
  if (kind === 'string') return /^(["'])(?:\\[^]|(?!\1)[^\\])*\1$/.test(text) ? '' : text.charAt(0)
  return kind === 'url' && !text.endsWith(')') ? ')' : ''
}

/**
 * A style sheet that another one can follow in the same file. A page ends each
 * with its element, so what it leaves open, or one bracket too many, does no
 * harm there.
 */
export function ended(css: string): string {
  const open: string[] = [], tokens = tokensOf(css), last = tokens.at(-1), whole = last ? `${css}${restOf(last)}` : css
  let isEven = true
  for (const token of tokens) {
    const end = closes(token)
    if (end) open.push(end)
    else if (token.kind === 'mark' && token.text === open.at(-1)) open.pop()
    else if (token.text === '}' && !open.length) isEven = false
  }
  // A brace too many begins a rule, and an empty block ends that.
  return isEven && !open.length ? whole : `${whole}${open.reverse().join('')} {}`
}

/** The first of these marks that stands in no bracket, from here on, or the end. */
function seek(tokens: readonly Token[], start: number, marks: string): number {
  const open: string[] = []
  for (let i = start; i < tokens.length; i++) {
    const token = tokens[i]!, closing = closes(token)
    if (token.kind === 'mark' && !open.length && marks.includes(token.text)) return i
    if (closing) open.push(closing)
    else if (token.kind === 'mark' && token.text === open.at(-1)) open.pop()
  }
  return tokens.length
}

/** A rule as it is written: what stands before its block, with the comments there, and what stands in the block. One that ends without a block has none. */
export interface Rule { readonly head: string; readonly block: string | undefined }

/** The outermost rules of a style sheet. A browser drops one that has a brace or a semicolon too many before its block, so that is none of them. */
export function rulesIn(css: string): Rule[] {
  const tokens = tokensOf(css), rules: Rule[] = [], place = (i: number) => tokens[i]?.from ?? css.length, textAt = (i: number) => tokens[i]?.text
  for (let at = 0; at < tokens.length;) {
    const first = tokens[at]?.kind === 'space' ? at + 1 : at, isAt = tokens[first]?.kind === 'at'
    if (first === tokens.length) break
    let open = seek(tokens, first, '{;}')
    const isWhole = textAt(open) === '{' || (isAt && textAt(open) !== '}')
    if (!isWhole) open = seek(tokens, open, isAt ? '{;' : '{')
    const hasBlock = textAt(open) === '{', end = hasBlock ? seek(tokens, open + 1, '}') : open
    if (isWhole) rules.push({ head: css.slice(place(at), place(open)).trim(), block: hasBlock ? css.slice(place(open + 1), place(end)) : undefined })
    at = end + 1
  }
  return rules
}

/** The terms of one value on its own. */
export const termsOf = (value: string): Term[] => nested(tokensOf(value))

interface Scope { readonly selectors: readonly string[]; readonly within: readonly string[] }
const NOWHERE: Scope = { selectors: [], within: [] }

/** Every declaration of a style sheet, or of a style attribute, in the order that they are written. */
export function declarations(source: string, of: 'sheet' | 'attribute'): Declaration[] {
  const tokens = tokensOf(source), found: Declaration[] = [], around: Scope[] = []
  const is = (at: number, mark: string) => { const token = tokens[at]; return token?.kind === 'mark' && token.text === mark }

  /** A name, a colon, and a value that is no block of rules. Gives where it ends. */
  const declared = (start: number, { selectors, within }: Scope): number | undefined => {
    const { text, from } = tokens[start]!, own = text.startsWith('--')
    let colon = start + 1
    while (tokens[colon]?.kind === 'space') colon++
    if (!is(colon, ':')) return undefined
    const end = seek(tokens, colon + 1, own ? ';}' : ';}{')
    if (is(end, '{')) return undefined
    const all = nested(tokens.slice(colon + 1, end)), [mark, word] = all.slice(-2)
    const important = mark?.kind === 'mark' && mark.text === '!' && word?.kind === 'word' && word.text.toLowerCase() === 'important'
    const terms = important ? all.slice(0, -2) : all, begins = terms[0]?.from ?? tokens[colon]!.to
    found.push({
      from, to: is(end, ';') ? tokens[end]!.to : all.at(-1)?.to ?? tokens[colon]!.to,
      property: own ? text : text.toLowerCase(), value: { from: begins, to: terms.at(-1)?.to ?? begins }, terms, important, selectors, within,
    })
    return end
  }

  for (let at = 0; at < tokens.length;) {
    const { kind, from } = tokens[at]!, scope = around.at(-1) ?? NOWHERE, inside = around.length > 0 || of === 'attribute'
    if (kind === 'space' || is(at, ';')) { at++; continue }
    if (is(at, '}')) { around.pop(); at++; continue }
    const after = inside && kind === 'word' ? declared(at, scope) : undefined
    if (after !== undefined) { at = after; continue }
    // What is no declaration begins a rule. One that ends without a block says nothing of an element.
    const open = seek(tokens, at, inside || kind === 'at' ? '{;}' : '{')
    if (!is(open, '{')) { at = open; continue }
    const before = source.slice(from, tokens[open]!.from).replace(/\/\*[^]*?\*\//g, ' ').replace(/\s+/g, ' ').trim()
    around.push(kind === 'at' ? { ...scope, within: [...scope.within, before] } : { ...scope, selectors: [...scope.selectors, before] })
    at = open + 1
  }
  return found
}

/** The parts of a value between marks such as a comma. */
export function parted(terms: readonly Term[], mark: string): Term[][] {
  const parts: [Term[], ...Term[][]] = [[]]
  for (const term of terms) { if (term.kind === 'mark' && term.text === mark) parts.push([]); else (parts.at(-1) ?? parts[0]).push(term) }
  return parts
}

/** Every term, each before those inside it. */
export function* deep(terms: readonly Term[]): Generator<Term> {
  const left = terms.toReversed()
  for (let term = left.pop(); term; term = left.pop()) {
    yield term
    if (term.kind === 'call' || term.kind === 'block') for (let i = term.inside.length; i--;) left.push(term.inside[i]!)
  }
}
