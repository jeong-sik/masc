// The Markdown of a design file: its headings, its blocks of YAML, and what its
// lists and tables say of one thing at a time.

/** One cell of a table, or what stands beside the name of an item. */
export interface Cell {
  /** What its column is for. An item has none. */
  readonly head: string
  readonly text: string
  /** Whether all of it is written as code. */
  readonly isCode: boolean
}
/** An item of a list, or a row of a table. */
export interface Entry {
  /** The heading right above it, and the one of its section. */
  readonly heading: string
  readonly section: string
  /** What it begins with, which can be a value where nothing has a name. */
  readonly first: Cell
  readonly beside: readonly Cell[]
  /** What it says after that. */
  readonly words: string | undefined
}
export interface Prose {
  readonly title: string | undefined
  /** The headings of its sections. */
  readonly sections: readonly string[]
  /** Blocks of YAML, each with the line that it begins on. */
  readonly blocks: readonly { readonly line: number; readonly text: string }[]
  readonly entries: readonly Entry[]
}

/** The words of a piece of Markdown, without its signs. */
export const plainText = (markdown: string): string => markdown.replace(/<!--.*?(?:-->|$)|<\/?[a-z][^<>]*>/gis, ' ').replace(/!?\[([^[\]]*)\]\([^()]*\)/g, '$1')
  .replace(/\*\*|__|~~|`/g, '').replace(/(^|[\s(])[*_](\S(?:.{0,200}?\S)?)[*_](?=$|[\s).,:;])/g, '$1$2').replace(/\\([!-/:-@[-`{-~])/g, '$1').replace(/\s+/g, ' ').trim()
const cellOf = (markdown: string, head = ''): Cell => { const text = markdown.replace(/\*\*|__/g, '').trim(); return { head, text: plainText(text), isCode: text.startsWith('`') && closes(text) === text.length } }

/** What stands where there is nothing to say. */
export const NOTHING = /^(?:|[-–—─]+|normal|none|auto|n\/a)$/i
/** What a value begins with: a sign and digits, a colour in digits, or a function. */
export const VALUE = /^(?:[~≈<>≤≥]?\s*[-+]?[.\d]|#[\da-f]{3}|[a-z][a-z-]*\()/i
const REFERENCE = /^\{[^{}]+\}/, isValue = (text: string) => VALUE.test(text) || REFERENCE.test(text)
const isWords = (text: string) => /\p{L}/u.test(text) && !VALUE.test(text) && !NOTHING.test(text)
/** What is said after a value. That can begin with the same value once more. */
const wordsIn = (markdown: string): string | undefined => { const text = plainText(markdown).replace(/^\s*[(（]\s*[~≈]?[-+]?[\d.]+\s*(?:px|rem|em|%|ms|s)?\s*[)）]|^\W*#[\da-f]{3,8}\s*,/i, '').replace(/^[\s:：—–.,;、。]+|^-\s+/, '').replace(/^\(([^()]*)\)$|^（([^（）]*)）$/, '$1$2'); return /\p{L}/u.test(text) ? text : undefined }

// -- One item. --

/** The end of the code or the brackets that open at the beginning of a text. */
function closes(text: string): number | undefined {
  const [fence] = /^`+/.exec(text) ?? []
  if (fence !== undefined) { const end = text.indexOf(fence, fence.length); return end < 0 ? undefined : end + fence.length }
  let open = 0
  for (const { 0: sign, index } of text.matchAll(/[()（）]/g)) { open += sign === '(' || sign === '（' ? 1 : -1; if (!open) return index + 1 }
  return undefined
}
/** What comes after a value that is told by itself: nothing, or a sign that begins the words. After most signs another value would make it one of several. */
const ENDS = /^\s*(?:$|[;.(（]|[—–:：,](?!\s*(?:[~#\d]|`(?!--)))|-\s)/, IN_BRACKETS = /^\s*(?:\(((?:[^()]|\([^()]*\))*)\)|（([^（）]*)）)/
const isAlone = (after: string) => ENDS.test(after) && ENDS.test(after.replace(IN_BRACKETS, ''))
const BEGINS = /^(?:\{[^{}]+\}|#[\da-f]{3,8}\b|[a-z][a-z-]*\([^()]*(?:\([^()]*\)[^()]*)*\)|[-+]?[\d.]+(?:px|rem|em|%|ms|s)?)/i
/** The value that a text begins with, and the rest. Of several values nothing tells which one is meant, so they stay together. */
function valueIn(text: string): readonly [value: string, rest: string] | undefined {
  const to = (text.startsWith('`') ? closes(text) : undefined) ?? BEGINS.exec(text)?.[0].length
  if (to === undefined || !isAlone(text.slice(to))) return to === undefined ? undefined : [text, '']
  const value = text.slice(0, to), rest = text.slice(to), [again = '', px, sign] = /^\s*[(（]\s*([\d.]+px)\s*([)）,、])/.exec(rest) ?? []
  // Which of the two holds is for the reader of values to know.
  return px !== undefined && /rem`?$/i.test(value) ? [`${plainText(value)} (${px})`, `${/[,、]/.test(sign ?? '') ? '(' : ''}${rest.slice(again.length)}`] : [value, rest]
}
/** What a sentence is about: the first thing that it refers to, or the one value in it, which is code or stands in brackets by itself. */
function valueWithin(text: string): string | undefined {
  const all = [...text.matchAll(/`[^`]+`|\([^()`]+\)|（[^（）`]+）/g)].map(([piece]) => piece.slice(1, -1).trim()), values = new Set(all.filter(piece => VALUE.test(piece) && BEGINS.exec(piece)?.[0] === piece))
  return all.find(piece => REFERENCE.test(piece)) ?? (values.size === 1 ? [...values][0] : undefined)
}

/** What an item begins with. Only what is bold or code is a name also in a sentence. */
interface Begun { readonly name: string; readonly rest: string; readonly isName: boolean }
function begunBy(text: string): Begun {
  const [bold = '', , name = ''] = /^(\*\*|__)(.+?)\1/.exec(text) ?? [], code = text.startsWith('`') ? closes(text) : undefined
  if (bold) {
    // Some have the colon in bold, too, and some the value.
    const [, said = '', colon = ''] = /^(.*?)([:：]?)\s*$/.exec(name) ?? [], [, own = '', inside = ''] = /^(.*\S)\s*([(（][^()（）]*[)）])$/.exec(said) ?? [], hasValue = isValue(plainText(inside.slice(1, -1)))
    return { name: hasValue ? own : said, rest: `${hasValue ? inside : ''}${colon}${text.slice(bold.length)}`, isName: true }
  }
  const [declared = '', property = '', value = ''] = /^`(--[\w-]+)\s*:\s*([^`]+)`/.exec(text) ?? []
  if (declared) return { name: property, rest: `: \`${value}\`${text.slice(declared.length)}`, isName: true }
  const end = code ?? text.search(/\s*(?:[(（:：`]|\s[—–-]\s)/)
  return { name: text.slice(0, Math.max(0, end)), rest: text.slice(Math.max(0, end)), isName: code !== undefined }
}
/** What begins the words after a value in brackets, and what stands between two names that something is said of at once. */
const THEN = /^\s*(?:$|[;.,:：—–(（]|-\s)/, AND = /^\s*(?:and|&|\+|\/|,|·|、)\s*(?=\*\*|__)/i

type Under = Pick<Entry, 'heading' | 'section'>
/** `**Ink** (`#222`): words`, also of several at once, `Ink: #222 — words`, `**2px** — words`, and a sentence that has a value in it. */
function itemOf(markdown: string, under: Under): Entry[] {
  const text = markdown.replace(/\s+/g, ' ').trim(), named: (readonly [name: string, beside: string, more: string])[] = []
  let { name, rest, isName } = begunBy(text)
  for (let inside = IN_BRACKETS.exec(rest); name && inside; inside = IN_BRACKETS.exec(rest)) {
    const [value, more] = valueIn((inside[1] ?? inside[2] ?? '').trim()) ?? [], after = rest.slice(inside[0].length), next = AND.exec(after)
    if (value === undefined || !(next || THEN.test(after))) break
    named.push([name, value, more ?? ''])
    rest = after
    if (!next) break
    ;({ name, rest } = begunBy(after.slice(next[0].length)))
  }
  if (named.length) return named.map(([name, value, more]) => ({ ...under, first: cellOf(name), beside: [cellOf(value)], words: [wordsIn(more), wordsIn(rest)].filter(Boolean).join(': ') || undefined }))

  const first = cellOf(name), said = /^\s*(?:[:：]|[—–-]\s)\s*(.*)$/s.exec(rest)?.[1]
  if (first.text && said !== undefined) { const [value, more = ''] = valueIn(said) ?? []; return [{ ...under, first, beside: value === undefined ? [] : [cellOf(value)], words: wordsIn(value === undefined ? said : more) }] }
  const value = valueWithin(isName ? rest : text), words = plainText(text)
  // A value that others stand beside is no name of them.
  if (isName) return [{ ...under, first: value !== undefined && VALUE.test(first.text) ? cellOf(text) : first, beside: value === undefined || VALUE.test(first.text) ? [] : [cellOf(value)], words }]
  return value === undefined ? [] : [{ ...under, first: cellOf(value), beside: [], words }]
}

// -- One row. --

/** The heads of columns whose cells are values, also where one of them is written in words. */
const VALUES = /size|weight|height|spacing|tracking|famil|face|^font$|value|hex|rgb|colou?r/i
const cellsOf = (row: string): string[] => row.trim().replace(/^\||\|$/g, '').split(/(?<!\\)\|/).map(cell => cell.replaceAll('\\|', '|'))
function rowOf([name = '', ...others]: readonly string[], heads: readonly string[], under: Under): Entry[] {
  const first = cellOf(name, heads[0]), cells = others.map((cell, i) => cellOf(cell, heads[i + 1])), last = cells.at(-1), hasWords = last !== undefined && isWords(last.text) && !VALUES.test(last.head)
  // The last column is for words, where it has any that are no value.
  return first.text ? [{ ...under, first, beside: (hasWords ? cells.slice(0, -1) : cells).filter(({ text }) => !NOTHING.test(text)), words: hasWords ? last.text : undefined }] : []
}

// -- All of it. --

export function proseOf(source: string, first: number): Prose {
  const rows = source.split('\n'), blocks: { line: number; text: string }[] = [], entries: Entry[] = [], sections: string[] = [], headings: string[] = []
  let title: string | undefined, item: string[] = [], heads: readonly string[] | undefined
  const under = (): Under => ({ heading: headings.at(-1) ?? '', section: headings[1] ?? headings[0] ?? '' })
  const done = () => { if (item.length) entries.push(...itemOf(item.join(' '), under())); item = [] }
  for (let at = 0; at < rows.length; at++) {
    const row = rows[at] ?? '', [, fence, language = ''] = /^\s*(`{3,}|~{3,})\s*([\w-]*)/.exec(row) ?? [], [, signs, heading = ''] = /^(#{1,6})\s+(.*)$/.exec(row) ?? [], [, listed] = /^\s*(?:[-*+]|\d+[.)])\s+(\S.*)$/.exec(row) ?? []
    // Other lines of an item go on with it.
    if (item.length && row.trim() && !fence && !signs && listed === undefined && !/^\s*\|/.test(row)) { item.push(row.trim()); continue }
    done()
    if (!/^\s*\|/.test(row)) heads = undefined
    if (fence) {
      const begins = at + 1
      while (++at < rows.length && !((rows[at] ?? '').trim().startsWith(fence) && /^\s*[`~]+\s*$/.test(rows[at] ?? ''))) { /* It goes on. */ }
      if (/^ya?ml$/i.test(language)) blocks.push({ line: first + begins, text: rows.slice(begins, at).join('\n') })
    } else if (signs) {
      const text = plainText(heading.replace(/\s#+\s*$/, ''))
      if (signs.length === 1) title ??= text
      if (signs.length === 2) sections.push(text)
      headings.length = signs.length
      headings[signs.length - 1] = text
    } else if (listed !== undefined) item = [listed]
    else if (/^\s*\|/.test(row)) {
      if (heads) entries.push(...rowOf(cellsOf(row), heads, under()))
      else if (/^\s*\|?\s*:?-+:?\s*(?:\||$)/.test(rows[at + 1] ?? '')) { heads = cellsOf(row).map(plainText); at++ }
    }
  }
  done()
  return { title, sections, blocks, entries }
}
