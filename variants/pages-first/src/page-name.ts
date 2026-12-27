// What a page of a sheet is called. Its element says it. Its file and its
// pictures have that name, and so do the marks of all that stands on it.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { attributeOf } from './tree.ts'

/** An author names a page with it, on the element that holds all of that page. */
export const PAGE_NAME = 'data-page'

/** Small letters and digits, with a hyphen between two words. A file can be called so anywhere. */
export const NAME = /^[a-z][a-z\d]*(-[a-z\d]+)*$/
/** These name something else: an element, a size, the text that holds the pages, and all pages in one file. */
const TAKEN = /^(?:e\d+|slide|dark|sheet|prototype)$/
/** It stands in the names of files, and over a picture. */
const LONGEST = 40
export const isTaken = (name: string): boolean => TAKEN.test(name)
export const isPageName = (name: string): boolean => NAME.test(name) && name.length <= LONGEST && !isTaken(name)

/** The page that begins with an element. A name that no page can have begins none. */
export function pageNamed(element: Tree.Element): string | undefined {
  const name = attributeOf(element, PAGE_NAME)
  return name !== undefined && isPageName(name) ? name : undefined
}

/** What a page is called once it has left. The one page of a sheet that names none is page.html. */
export const fileOf = (page = 'page'): string => `${page}.html`

/** `menu:` before the marks of a page, and nothing before those of what stands outside of all pages. */
export const before = (page: string | undefined): string => (page === undefined ? '' : `${page}:`)
/** The page that a mark is on, such as `menu:e12/e3`. */
export const pageIn = (mark: string): string | undefined => /^([^:]+):/.exec(mark)?.[1]
/** The element that holds all of a page is the first one there. */
export const firstOf = (page: string): string => `${before(page)}e1`
/** A page by its name alone is that element. */
export const asMark = (place: string): string => (isPageName(place) ? firstOf(place) : place)
