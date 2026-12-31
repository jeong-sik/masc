// The styles of a part for whoever takes it alone, into a site that has styles of
// its own: they hold inside the part and nowhere else. What a release shows of
// itself loads them as they were written, since a rule in a scope wins over one
// of the same weight outside, wherever the two stand. The page as a whole keeps
// to itself in another way, in page.ts.
import { type Rule, rulesIn, type Term, termsOf } from '../syntax.ts'

/** Goes to the last element that a selector names, so that the others can stand around the part, as `.night` can. It adds no weight. */
const INSIDE = ':where(:scope, :scope *)'
/** These hold rules for elements. Any other with an @ gives a name to something, for the whole page wherever it stands. */
const HOLDS_RULES = /^@(?:media|supports|container|layer|starting-style)(?![\w-])/i, OWN_SCOPE = /^@scope(?![\w-])/i
/** A comment, and those that stand before a rule. */
export const COMMENTS = /\/\*[^]*?\*\//g
const BEFORE = /^(?:\s|\/\*[^]*?\*\/)*/, COMBINATORS = '>+~'
/** Those that can be written with one colon. */
export const PSEUDO_ELEMENT = /^(?:before|after|first-line|first-letter)$/i

export const isMark = (term: Term | undefined, marks: string): boolean => term?.kind === 'mark' && marks.includes(term.text)
export const isWord = (term: Term | undefined, words: RegExp): boolean => term?.kind === 'word' && words.test(term.text)

/** What a selector says of each element that it names, the outermost first. */
export function elementsOf(selector: string): readonly (readonly Term[])[] {
  const all: Term[][] = []
  let before: Term | undefined
  for (const term of termsOf(selector)) {
    const isNext = !before || isMark(before, COMBINATORS) || /\s/.test(selector.slice(before.to, term.from).replace(COMMENTS, ''))
    if (isNext) all.push([])
    if (!isMark(term, COMBINATORS)) all.at(-1)!.push(term)
    before = term
  }
  return all.filter(one => one.length)
}

/** The rules that stand around a part or a page, and those that hold inside of it. */
const HALVES = ['around', 'inside'] as const
type Half = (typeof HALVES)[number]
/** How a selector is written where its rules go, and what they say there where that is something else. */
export interface Said { readonly selector: string; readonly block?: string }
export type Put = Readonly<Partial<Record<Half, readonly Said[]>>>
/** The two elements that a page has around everything. */
const PAGE_ELEMENT = /^(?:html|body)$/i
/** What else finds the outer one. */
export const PAGE_ROOT = /^(?:root|scope)$/i
/** Whether what is said of an element says that it is one of those. */
export const isOfPage = (element: readonly Term[]): boolean => isWord(element[0], PAGE_ELEMENT) || element.some((term, i) => isMark(term, ':') && isWord(element[i + 1], PAGE_ROOT))
/** Where what is said of an element goes on to a piece of it, such as `::before`. */
export const pieceIn = (element: readonly Term[]): number => element.findIndex((term, i) => isMark(term, ':') && (isMark(element[i + 1], ':') || isWord(element[i + 1], PSEUDO_ELEMENT)))
/** The page itself is around every part. */
function putInPart(selector: string): Put {
  const named = elementsOf(selector).at(-1)!, after = pieceIn(named), element = after < 0 ? named : named.slice(0, after), end = named[after]?.from ?? named.at(-1)!.to
  return isOfPage(element) ? { around: [{ selector }] } : { inside: [{ selector: `${selector.slice(0, end)}${INSIDE}${selector.slice(end)}` }] }
}

/** The selectors of a list. One that a browser drops takes the others with it. In a scope, or inside another rule, it would take one that begins with `>`. */
export function selectorsOf(list: string): readonly string[] {
  const commas = termsOf(list).filter(term => isMark(term, ','))
  const all = [...commas, undefined].map((comma, i) => list.slice(commas[i - 1]?.to ?? 0, comma?.from).trim())
  return all.every(one => { const terms = termsOf(one); return terms.length > 0 && ![terms[0], terms.at(-1)].some(term => isMark(term, COMBINATORS)) }) ? all : []
}

/** A rule that holds others, while these are sorted. */
interface Open extends Record<Half, string[]> { readonly head: string; readonly left: Rule[] }
const opened = (head: string, css: string): Open => ({ head, left: rulesIn(css).reverse(), around: [], inside: [] })

/** By a list, since rules can nest deeper than a function can call itself. */
export function halvesOf(css: string, put: (selector: string, block: string) => Put): Readonly<Record<Half, readonly string[]>> {
  const whole = opened('', css), open = [whole]
  for (let now = open.at(-1); now; now = open.at(-1)) {
    const { around, inside } = now, rule = now.left.pop()
    if (!rule) {
      open.pop()
      const outer = open.at(-1)
      if (outer) for (const half of HALVES) if (now[half].length) outer[half].push(`${now.head} {\n${now[half].join('\n')}\n}`)
      continue
    }
    const { head, block } = rule, kind = head.replace(COMMENTS, ' ').trim()
    if (block === undefined) around.push(`${head};`)
    else if (HOLDS_RULES.test(kind)) open.push(opened(head, block))
    else if (OWN_SCOPE.test(kind)) {
      // It can begin at the outermost element of the part as well.
      const start = termsOf(head)[1], roots = start?.kind === 'block' ? selectorsOf(head.slice(start.from + 1, start.to - 1)).map(one => put(one, '')) : [], begins = HALVES.flatMap(half => roots.flatMap(one => one[half] ?? [])).map(({ selector }) => selector).join(', ')
      inside.push(`${start && begins ? `${head.slice(0, start.from)}(${begins})${head.slice(start.to)}` : head} {${block}}`)
    } else if (kind.startsWith('@')) around.push(`${head} {${block}}`)
    else {
      const [before] = BEFORE.exec(head)!, all = selectorsOf(head.slice(before.length)).map(one => put(one, block))
      for (const half of HALVES) for (const [says, same] of Map.groupBy(all.flatMap(one => one[half] ?? []), one => one.block ?? block)) now[half].push(`${before}${[...new Set(same.map(({ selector }) => selector))].join(', ')} {${says}}`)
    }
  }
  return whole
}

/** `root` finds the elements that the part stands in, or that it puts there outermost. */
export function scopedCss(css: string, root: string): string {
  const { around, inside } = halvesOf(css, putInPart)
  return `${[...around, ...(inside.length ? [`@scope (${root}) {\n${inside.join('\n')}\n}`] : [])].join('\n')}\n`
}
