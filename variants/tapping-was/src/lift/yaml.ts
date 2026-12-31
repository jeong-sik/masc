// The part of YAML 1.2 that design files are written in: maps and lists by their
// indents or in brackets, and texts in each of their quotes. Every value comes
// out as the text that it is, since CSS reads it later. Where a line is no YAML
// but can only mean one thing, it is read so and told. What else YAML has, such
// as anchors, is told and left out, with all that stands further in.
import { refuse } from '../expression.ts'
import type { Outcome } from '../loss.ts'
import { type Branch, DEEPEST, type Json } from './dtcg.ts'

/** A line that was read in another way than YAML has it, or not at all. */
export interface Odd { readonly line: number; readonly outcome: Outcome; readonly why: string }

const BARE = 'A text that has a colon and a space in it, or a sign such as > before it, has to stand in quotes. It was read as one text.'
const AFTER = 'More follows after the closing sign of its value. All of it was read as one text, which has to stand in one pair of quotes.'
const HASH = 'A # after a space begins a comment, so other programs find no value there. It was read as the colour that it is meant to be, which has to stand in quotes.'
const BRACES = 'A name in braces has to stand in quotes, as in "{colors.ink}". It was read as if it did.'
const DEEPER = 'It stands further in than the line before it, which has a value of its own. It was not read.'
const NEITHER = 'It is neither a name with a colon and a space after it nor an item of a list. It was not read.'
const ANCHOR = 'Anchors and tags are not read. A text that begins with &, * or ! has to stand in quotes.'
const OPEN = 'Its quotes or brackets are never closed. It was not read.'

const BLANK = /^\s*(?:#.*)?$|^(?:---|\.\.\.)\s*$/, DASH = /^-(?:\s|$)/, FOLDS = /^[|>][-+\d]*\s*(?:#.*)?$/
const HEX = /^#(?:[\da-f]{3,4}|[\da-f]{6}|[\da-f]{8})(?=\s|$)/i, REFERENCE = /^\{[\w-]+(?:\.[\w-]+)+\}/
/** Signs that no text begins with, unless it stands in quotes. */
const SIGNS = /^[[\]{},&*!|>%@`#]/

// -- Texts. --

/** By its opening sign, a text in quotes, and the rest of one that began in a line before. */
const QUOTED = { '"': [/"[^"\\]*(?:\\.[^"\\]*)*"/sy, /[^"\\]*(?:\\.[^"\\]*)*"/sy], "'": [/'[^']*(?:''[^']*)*'/sy, /[^']*(?:''[^']*)*'/sy] } as const
const isQuote = (sign: string | undefined): sign is keyof typeof QUOTED => sign === '"' || sign === "'"
const found = (pattern: RegExp, text: string, at: number): string | undefined => { pattern.lastIndex = at; return pattern.exec(text)?.[0] }
const quotedAt = (text: string, at: number): string | undefined => { const sign = text[at]; return isQuote(sign) ? found(QUOTED[sign][0], text, at) : undefined }

const ESCAPES: Readonly<Record<string, string>> = { n: '\n', t: '\t', r: '\r', 0: '\0', ' ': ' ', '"': '"', '/': '/', '\\': '\\', _: '\u00a0' }
const unquoted = (text: string): string => (text.startsWith("'") ? text.slice(1, -1).replaceAll("''", "'")
  : text.slice(1, -1).replace(/\\(?:x([\da-f]{2})|u([\da-f]{4})|(.))/gis, (whole, two?: string, four?: string, one = '') => { const code = two ?? four; return code ? String.fromCharCode(parseInt(code, 16)) : ESCAPES[one] ?? whole }))
/** Without the comment that a line ends with. */
const uncommented = (text: string): string => { const at = text.search(/\s#/); return (at < 0 ? text : text.slice(0, at)).trim() }
/** The name that a line begins with, and what stands after its colon. */
function named(text: string): readonly [name: string, rest: string] | undefined {
  if (SIGNS.test(text)) return undefined
  const quotes = quotedAt(text, 0), at = quotes?.length ?? text.search(/:(?:\s|$)/), after = text.slice(at)
  return at > 0 && /^\s*:(?:\s|$)/.test(after) ? [quotes === undefined ? text.slice(0, at).trimEnd() : unquoted(quotes), after.slice(after.indexOf(':') + 1).trim()] : undefined
}

// -- Lines. --

/** What a text says, and what was odd about it. `first` is the line of the file that it begins on. */
export function yamlOf(source: string, first: number): { readonly tree: Json; readonly odd: readonly Odd[] } {
  const rows = source.split('\n'), odd: Odd[] = []
  let at = 0, depth = 0
  const tell = (line: number, outcome: Outcome, why: string) => { odd.push({ line: first + line, outcome, why }) }
  /** The next line that says something. */
  const next = (): { readonly indent: number; readonly text: string } | undefined => {
    while (at < rows.length && BLANK.test(rows[at] ?? '')) at++
    const row = rows[at], indent = row?.search(/[^ ]/) ?? 0
    if (row?.[indent] === '\t') return refuse(`line ${first + at} is indented with a tab, and YAML takes only spaces there`)
    return row === undefined ? undefined : { indent, text: row.trim() }
  }
  const skip = (indent: number) => { for (let row = next(); row && row.indent > indent; row = next()) at++ }
  const deeper = <T>(work: () => T): T => { if (++depth > DEEPEST) return refuse(`the names in it go more than ${DEEPEST} deep`); const is = work(); depth--; return is }

  const block = (indent: number): Json => deeper(() => (DASH.test(next()?.text ?? '') ? list(indent) : map(indent)))
  const map = (indent: number): Branch => {
    const all = new Map<string, Json>()
    for (let row = next(); row && row.indent >= indent; row = next()) {
      const line = at++, [name, rest = ''] = named(row.text) ?? []
      if (row.indent > indent || name === undefined) { tell(line, 'dropped', row.indent > indent ? DEEPER : NEITHER); skip(row.indent); continue }
      const is = value(rest, indent, line, true)
      if (all.has(name)) tell(line, 'dropped', `${name} stands there twice, and the first one was taken.`); else if (is !== undefined) all.set(name, is)
    }
    return Object.fromEntries(all)
  }
  const list = (indent: number): Json[] => {
    const all: Json[] = []
    for (let row = next(); row && row.indent >= indent && (row.indent > indent || DASH.test(row.text)); row = next()) {
      if (row.indent > indent) { tell(at++, 'dropped', DEEPER); skip(row.indent); continue }
      const rest = row.text.slice(1).trimStart(), inner = indent + row.text.length - rest.length
      // A map that begins beside the dash has its other names below the first one.
      if (named(rest)) { rows[at] = ' '.repeat(inner) + rest; all.push(block(inner)); continue }
      const is = value(rest, indent, at++, false)
      if (is !== undefined) all.push(is)
    }
    return all
  }

  /** What stands after a name or a dash, and goes on in the lines below that stand further in. Undefined where it is left out. */
  const value = (rest: string, indent: number, line: number, inMap: boolean): Json | undefined => {
    const [sign] = rest
    if (sign === undefined || sign === '#') {
      const row = next(), hex = HEX.exec(rest)?.[0]
      // The dashes of a list can stand right under its name.
      if (row && (row.indent > indent || (inMap && row.indent === indent && DASH.test(row.text)))) return block(row.indent)
      if (hex) tell(line, 'approximated', HASH)
      return hex ?? null
    }
    if (FOLDS.test(rest)) return written(sign === '|' ? '\n' : ' ', indent)
    if ('&*!'.includes(sign)) { tell(line, 'dropped', ANCHOR); skip(indent); return undefined }
    if (isQuote(sign)) return inQuotes(rest, sign, line)
    if (sign === '[' || sign === '{') return inBrackets(rest, indent, line)
    const all = [rest]
    for (let row = next(); row && row.indent > indent; row = next()) { all.push(row.text); at++ }
    const text = all.map(uncommented).join(' ')
    if (/:(?:\s|$)/.test(text) || SIGNS.test(text)) tell(line, 'approximated', BARE)
    return text
  }
  const written = (between: string, indent: number): string => {
    const all: string[] = []
    for (let row = rows[at]; row !== undefined && (!row.trim() || row.search(/\S/) > indent); row = rows[++at]) all.push(row.trim())
    return all.join(between).trim()
  }
  const inQuotes = (rest: string, sign: keyof typeof QUOTED, line: number): string | undefined => {
    const all = [rest]
    if (quotedAt(rest, 0) === undefined) for (let isOpen = true; isOpen && at < rows.length; at++) { const row = rows[at]?.trim() ?? ''; all.push(row); isOpen = found(QUOTED[sign][1], row, 0) === undefined }
    const text = all.join(' '), is = quotedAt(text, 0)
    // Whatever it was meant to hold, the lines below it are read by themselves.
    if (is === undefined) { tell(line, 'dropped', OPEN); at = line + 1; return undefined }
    if (!uncommented(text.slice(is.length))) return unquoted(is)
    tell(line, 'approximated', AFTER)
    return uncommented(text)
  }
  const inBrackets = (rest: string, indent: number, line: number): Json | undefined => {
    const reference = REFERENCE.exec(rest)?.[0], all = [rest]
    if (reference) { tell(line, 'approximated', BRACES); return reference }
    for (let row = next(); row && (row.indent > indent || /^[\]}]/.test(row.text)); row = next()) { all.push(row.text); at++ }
    const text = all.join('\n'), closed = piecesOf(text)
    if (!closed) { tell(line, 'dropped', OPEN); return undefined }
    if (uncommented(text.slice(closed.end))) tell(line, 'dropped', 'More follows after its closing bracket, and was not read.')
    return deeper(() => treeOf(closed.pieces))
  }

  const row = next()
  return { tree: row ? block(row.indent) : {}, odd }
}

// -- What stands in brackets. --

const PLAIN = /(?:[^,[\]{}:\n#]|(?<!\s)#|:(?![\s,[\]{}]))+/y
/** Brackets, commas, colons and texts, up to where the first bracket closes. Undefined where it does not. */
function piecesOf(text: string): { readonly pieces: readonly string[]; readonly end: number } | undefined {
  const pieces: string[] = [], open: string[] = []
  for (let at = 0; at < text.length;) {
    const sign = text[at] ?? ''
    if (/\s/.test(sign)) { at++; continue }
    if (sign === '#' && /\s/.test(text[at - 1] ?? '')) { const end = text.indexOf('\n', at); at = end < 0 ? text.length : end; continue }
    const words = isQuote(sign) ? quotedAt(text, at) : found(PLAIN, text, at)
    if (words !== undefined) { pieces.push(words.trim()); at += words.length; continue }
    if (isQuote(sign)) return undefined
    if (sign === '[' || sign === '{') { if (open.length >= DEEPEST) return undefined; open.push(sign === '[' ? ']' : '}') }
    if ((sign === ']' || sign === '}') && open.pop() !== sign) return undefined
    pieces.push(sign)
    at++
    if (!open.length) return { pieces, end: at }
  }
  return undefined
}
function treeOf(pieces: readonly string[]): Json {
  let at = 0
  const passes = (sign: string) => { const is = pieces[at] === sign; if (is) at++; return is }
  const one = (): Json => {
    const piece = pieces[at] ?? ''
    // Nothing stands before one of these.
    if (/^[\]},:]?$/.test(piece)) return null
    at++
    if (piece === '[') { const all: Json[] = []; while (!passes(']')) { all.push(one()); passes(':'); passes(',') } return all }
    if (piece !== '{') return isQuote(piece[0]) ? unquoted(piece) : piece
    const all = new Map<string, Json>()
    while (!passes('}')) { const name = one(), is = passes(':') ? one() : null; if (typeof name === 'string') all.set(name, is); passes(',') }
    return Object.fromEntries(all)
  }
  return one()
}
