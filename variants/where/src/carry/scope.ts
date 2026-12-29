// The styles of a part for whoever takes it alone, into a site that has styles of
// its own: they hold inside the part and nowhere else. What a release shows of
// itself loads them as they were written, since a rule in a scope wins over one
// of the same weight outside, wherever the two stand.
import { type Rule, rulesIn, type Term, termsOf } from '../syntax.ts'

/** Goes to the last element that a selector names, so that the others can stand around the part, as `.night` can. It adds no weight. */
const INSIDE = ':where(:scope, :scope *)'
/** These hold rules for elements. Any other with an @ gives a name to something, for the whole page wherever it stands. */
const HOLDS_RULES = /^@(?:media|supports|container|layer|starting-style)(?![\w-])/i, OWN_SCOPE = /^@scope(?![\w-])/i
const COMMENTS = /\/\*[^]*?\*\//g, COMBINATORS = '>+~'
/** Those that can be written with one colon. */
const PSEUDO_ELEMENT = /^(?:before|after|first-line|first-letter)$/i

const isMark = (term: Term | undefined, marks: string): boolean => term?.kind === 'mark' && marks.includes(term.text)
const isWord = (term: Term | undefined, words: RegExp): boolean => term?.kind === 'word' && words.test(term.text)

interface Selector { readonly text: string; /** The page itself is around every part. */ readonly isOfPage: boolean }

/** None where a browser drops it. In a scope it would take one that begins with `>`. */
function selectorOf(text: string): Selector | undefined {
  const terms = termsOf(text), last = terms.at(-1)
  if (!last || isMark(terms[0], COMBINATORS) || isMark(last, COMBINATORS)) return undefined
  const from = terms.findLastIndex((term, i) => { const before = terms[i - 1]; return before && (isMark(before, COMBINATORS) || /\s/.test(text.slice(before.to, term.from).replace(COMMENTS, ''))) })
  const named = terms.slice(Math.max(from, 0)), after = named.findIndex((term, i) => isMark(term, ':') && (isMark(named[i + 1], ':') || isWord(named[i + 1], PSEUDO_ELEMENT)))
  const element = after < 0 ? named : named.slice(0, after), end = named[after]?.from ?? last.to
  const isOfPage = isWord(element[0], /^(?:html|body)$/i) || element.some((term, i) => isMark(term, ':') && isWord(element[i + 1], /^(?:root|scope)$/i))
  return { text: isOfPage ? text : `${text.slice(0, end)}${INSIDE}${text.slice(end)}`, isOfPage }
}

/** The selectors of a list. One that is wrong takes the others with it. */
function selectorsOf(list: string): readonly Selector[] {
  const commas = termsOf(list).filter(term => isMark(term, ','))
  const all = [...commas, undefined].map((comma, i) => selectorOf(list.slice(commas[i - 1]?.to ?? 0, comma?.from).trim()))
  return all.every(one => one !== undefined) ? all : []
}
const listed = (selectors: readonly Selector[]): string => selectors.map(s => s.text).join(', ')

/** The rules that stand around the scope of a part, and those inside of it. */
interface Halves { readonly around: string[]; readonly inside: string[] }
/** One that holds others, while these are sorted. */
interface Open extends Halves { readonly head: string; readonly left: Rule[] }
const opened = (head: string, css: string): Open => ({ head, left: rulesIn(css).reverse(), around: [], inside: [] })

/** By a list, since rules can nest deeper than a function can call itself. */
function halvesOf(css: string): Halves {
  const whole = opened('', css), open = [whole]
  for (let now = open.at(-1); now; now = open.at(-1)) {
    const { around, inside } = now, rule = now.left.pop()
    if (!rule) {
      open.pop()
      const outer = open.at(-1)
      if (outer) for (const half of ['around', 'inside'] as const) if (now[half].length) outer[half].push(`${now.head} {\n${now[half].join('\n')}\n}`)
      continue
    }
    const { head, block } = rule, kind = head.replace(COMMENTS, ' ').trim()
    if (block === undefined) around.push(`${head};`)
    else if (HOLDS_RULES.test(kind)) open.push(opened(head, block))
    else if (OWN_SCOPE.test(kind)) {
      // It can begin at the outermost element of the part as well.
      const start = termsOf(head)[1], begins = start?.kind === 'block' ? listed(selectorsOf(head.slice(start.from + 1, start.to - 1))) : ''
      inside.push(`${start && begins ? `${head.slice(0, start.from)}(${begins})${head.slice(start.to)}` : head} {${block}}`)
    } else if (kind.startsWith('@')) around.push(`${head} {${block}}`)
    else {
      const all = selectorsOf(head), ofPage = all.filter(s => s.isOfPage), others = all.filter(s => !s.isOfPage)
      if (ofPage.length) around.push(`${listed(ofPage)} {${block}}`)
      if (others.length) inside.push(`${listed(others)} {${block}}`)
    }
  }
  return whole
}

/** `root` finds the elements that the part stands in, or that it puts there outermost. */
export function scopedCss(css: string, root: string): string {
  const { around, inside } = halvesOf(css)
  return `${[...around, ...(inside.length ? [`@scope (${root}) {\n${inside.join('\n')}\n}`] : [])].join('\n')}\n`
}
