// The pages of a sheet. One text holds them all, such as the screens of an app
// or the slides of a talk, and what stands outside of them is on every one.
// Each is put together as if the others had never been written.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { listed, quoted } from './difference/say.ts'
import { type Element, elementsIn } from './nodes.ts'
import { isPageName, isTaken, PAGE_NAME } from './page-name.ts'
import { attributeOf, isBlank, isComment, isElement, isText, nodesOf, pageOf } from './tree.ts'

/** The pages of a sheet cannot be told apart, so none of them is drawn. */
export class Unclear extends Error {}

export interface Pages {
  /** Their names, in the order of the text. A sheet that names none is one page. */
  readonly names: readonly string[]
  /** What was written as a page and is none, a line for each place that it went into. */
  readonly lost: readonly string[]
}

const DOZEN = 12
/** What pages there are, for whoever asked for another one. */
export const thereAre = (names: readonly string[]): string =>
  !names.length ? 'the sheet names no page' : `there ${names.length > 1 ? 'are' : 'is'} ${names.length > DOZEN ? `${names.slice(0, DOZEN).join(', ')} and ${names.length - DOZEN} more` : listed(names)}`

interface Page extends Pick<Element, 'from' | 'to' | 'mark'> { readonly name: string; readonly element: Tree.Element }

/** Every page has these two, such as for a footer that is written once. */
export const NUMBERS = { number: '--page-number', count: '--page-count' } as const
export const numbersOf = (page: string, among: readonly string[]): string => `:root { ${NUMBERS.number}: ${among.indexOf(page) + 1}; ${NUMBERS.count}: ${among.length} }`

/** Of a name that a refusal repeats. */
const MOST_SAID = 40

function namesAt(sheet: Tree.Document, elements: readonly Element[], parts: readonly string[]): readonly Page[] {
  const all = new Map(elements.map(e => [e.from, e])), pages: Page[] = []
  for (const element of nodesOf(sheet)) {
    if (!isElement(element)) continue
    const name = attributeOf(element, PAGE_NAME), at = all.get(element.sourceCodeLocation?.startOffset ?? -1)
    // What has no mark is no thing on the page: its body, or a script that keeps something else under this name.
    if (name === undefined || !at) continue
    const { mark, from, to } = at
    if (isTaken(name)) throw new Unclear(`${PAGE_NAME}="${name}" at ${mark} is the name of something else here; call the page by what it shows, such as cover or p1`)
    if (!isPageName(name)) throw new Unclear(`${PAGE_NAME}=${quoted(name, MOST_SAID)} at ${mark} cannot name a page; write small letters and digits, with a hyphen between words, such as menu or order-done, and use another attribute for what is no page`)
    if (parts.includes(name)) throw new Unclear(`the page at ${mark} and a part are both called ${name}; give one of them another name`)
    pages.push({ name, element, mark, from, to })
  }
  return pages
}

/** An end tag does nothing past one of these, so what is closed around them stays open with them. */
const SHUT_IN = new Set(['table', 'object', 'marquee', 'applet'])
/** What keeps a page from standing beside the first one: an element that is still open there, or one around it. */
function apart(first: Page, page: Page, pages: readonly Page[], elements: readonly Element[]): string {
  const around = new Set<Tree.Node | null>(), way: Tree.Element[] = []
  for (let at = first.element.parentNode; at; at = isElement(at) ? at.parentNode : null) around.add(at)
  for (let at = page.element.parentNode; at && isElement(at) && !around.has(at); at = at.parentNode) way.unshift(at)
  const open = way.find(({ tagName }) => SHUT_IN.has(tagName)) ?? way[0], from = open?.sourceCodeLocation?.startOffset ?? -1
  const on = pages.find(one => from >= one.from && from < one.to), mark = elements.find(e => e.from === from)?.mark
  if (open && on && mark) return `the <${open.tagName}> at ${mark} is still open where the page ${page.name} begins, so ${page.name} went into it; write </${open.tagName}> before the page ${on.name} ends`
  return `the pages ${first.name} at ${first.mark} and ${page.name} at ${page.mark} do not stand beside each other; keep them all in one element`
}

const WRITTEN = new RegExp(String.raw`<[a-z][^<>]*\s${PAGE_NAME}\s*=\s*["']?([^"'\s>]*)`, 'gi')
/**
 * Pages in letters that a browser reads as something else: a style sheet, a
 * comment or a value that nobody closed goes on over the pages after it.
 */
function lostIn(source: string, sheet: Tree.Document, elements: readonly Element[], there: readonly string[]): string[] {
  if (!source.includes(PAGE_NAME)) return []
  const lost = new Map<string, string[]>()
  /** Looks between two places of the text, in something that begins at `at`. A style has no mark, so it is found by what holds it. */
  const search = (from: number, to: number, what: string, at: number) => {
    const names = [...source.slice(from, to).matchAll(WRITTEN)].map(([, name = '']) => name).filter(name => !there.includes(name)), holder = elements.findLast(e => e.from <= at && at < e.to)
    if (names.length) lost.set(`${what}${holder ? ` ${holder.from === at ? 'at' : 'in'} ${holder.mark}` : ''}`, names)
  }
  for (const node of nodesOf(sheet)) {
    const place = 'sourceCodeLocation' in node ? node.sourceCodeLocation : undefined
    if (!place) continue
    const { startOffset: from, endOffset: to } = place, inside = isElement(node) ? node.sourceCodeLocation?.startTag?.endOffset : undefined
    // Whoever puts a page into a comment as a whole wants it there.
    if (isComment(node) && !/^\s*</.test(node.data)) search(from, to, 'a comment', from)
    if (!isElement(node) || inside === undefined) continue
    search(from + 1, inside, `a value of the <${node.tagName}>`, from)
    // The parser does not say how far one goes that is open to the end of the text. Its letters do.
    if (node.tagName === 'template' || node.childNodes.every(isText)) search(inside, Math.max(to, node.childNodes.at(-1)?.sourceCodeLocation?.endOffset ?? 0), `the <${node.tagName}>`, from)
  }
  return [...lost].map(([into, names]) => (names.length > 1 ? `the pages ${listed(names)} are not drawn: they stand inside ${into}, which ends only after them` : `the page ${names.join()} is not drawn: it stands inside ${into}, which ends only after it`))
}

/** What pages a sheet has. No page can have the name of a part, since both name files. */
export function pagesIn(source: string, parts: readonly string[]): Pages {
  const sheet = pageOf(source), elements = elementsIn(sheet), pages = namesAt(sheet, elements, parts), [first] = pages
  for (const page of pages) {
    const twin = pages.find(({ name }) => name === page.name)!
    if (twin !== page) throw new Unclear(`${twin.mark} and ${page.mark} are both the page ${page.name}; give each page a name of its own`)
    if (first && first.element.parentNode !== page.element.parentNode) throw new Unclear(apart(first, page, pages, elements))
  }
  const names = pages.map(({ name }) => name)
  return { names, lost: lostIn(source, sheet, elements, names) }
}

/** Takes the other pages out of a sheet, each with the end of its line, and gives what is left of its text. `marks` are those of its elements, by their places in it. */
export function keepOnly(sheet: Tree.Document, source: string, name: string, marks: ReadonlyMap<number, string>): string {
  const named = (node: Tree.Node | undefined) => (node && isElement(node) && marks.has(node.sourceCodeLocation?.startOffset ?? -1) ? attributeOf(node, PAGE_NAME) : undefined)
  const kept = [...nodesOf(sheet)].find(node => named(node) === name), holder = kept && isElement(kept) ? kept.parentNode : undefined
  if (!holder) throw new Error(`the sheet has no page ${name}`)
  const isOther = (node: Tree.Node | undefined) => { const other = named(node); return other !== undefined && other !== name }
  const others = holder.childNodes.filter(isOther).flatMap(({ sourceCodeLocation: at }) => at ?? [])
  holder.childNodes = holder.childNodes.filter((node, i, all) => !isOther(node) && !(isText(node) && isBlank(node.value) && isOther(all[i - 1])))
  // The last one goes first, so that the places of those before it stay right.
  return others.toReversed().reduce((text, { startOffset, endOffset }) => text.slice(0, startOffset) + text.slice(endOffset), source)
}
