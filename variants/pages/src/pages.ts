// The pages of a sheet. One text holds them all, such as the screens of an app
// or the slides of a talk, and what stands outside of them is on every one.
// Each is put together as if the others had never been written.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { quoted } from './difference/say.ts'
import { marksIn, PAGE_NAME } from './expand.ts'
import { attributeOf, isBlank, isElement, isText, nodesOf } from './tree.ts'

export interface Page { readonly name: string; readonly mark: string; readonly element: Tree.Element }
export type Pages = { readonly ok: true; readonly pages: readonly Page[] } | { readonly ok: false; readonly why: string }

/** The name of a part has a hyphen and that of a page has none, so that a place says by itself in which of them it is. */
const WORD = /^[a-z][a-z\d]*$/
/** An element is called e12, and sheet.html is the text that holds the pages. */
const TAKEN = /^(?:e\d+|sheet)$/
/** Of a name that a refusal repeats. */
const MOST_SAID = 40

/** The pages in the order of the text, or why they cannot be told apart. A sheet that names none is one page. */
export function pagesIn(sheet: Tree.Document): Pages {
  const marks = marksIn(sheet), pages: Page[] = [], no = (why: string): Pages => ({ ok: false, why })
  for (const element of nodesOf(sheet)) {
    if (!isElement(element)) continue
    const name = attributeOf(element, PAGE_NAME), mark = marks.get(element.sourceCodeLocation?.startOffset ?? -1)
    // What has no mark is no thing on the page: its body, or a script that keeps something else under this name.
    if (name === undefined || mark === undefined) continue
    if (TAKEN.test(name)) return no(`"${name}" at ${mark} is the name of something else here; call the page by a word for what it shows, such as menu`)
    if (!WORD.test(name)) return no(`${quoted(name, MOST_SAID)} at ${mark} cannot name a page; write one word of small letters and digits that begins with a letter, such as menu`)
    const [first] = pages, twin = pages.find(page => page.name === name)
    if (twin) return no(`${twin.mark} and ${mark} are both the page ${name}; give each page a name of its own`)
    if (first && first.element.parentNode !== element.parentNode) return no(`the pages ${first.name} at ${first.mark} and ${name} at ${mark} do not stand beside each other; close each before the next one begins, and keep them all in one element`)
    pages.push({ name, mark, element })
  }
  return { ok: true, pages }
}

/** Takes the other pages out of a sheet, each with the end of its line. */
export function keepOnly(sheet: Tree.Document, name: string): void {
  const read = pagesIn(sheet)
  if (!read.ok) throw new Error(read.why)
  const others = new Set<Tree.Node | undefined>(read.pages.flatMap(page => (page.name === name ? [] : [page.element]))), holder = read.pages[0]?.element.parentNode
  // Whoever asks for a page has read which ones there are.
  if (!holder || others.size === read.pages.length) throw new Error(`the sheet has no page ${name}`)
  holder.childNodes = holder.childNodes.filter((node, i, all) => !others.has(node) && !(isText(node) && isBlank(node.value) && others.has(all[i - 1])))
}
