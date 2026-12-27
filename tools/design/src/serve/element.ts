// The markup of one element, as somebody wrote it.
import { type Element, elements } from '../nodes.ts'
import { asMark, isPageName, pageIn } from '../page-name.ts'
import { thereAre } from '../pages.ts'
import type { Answers } from '../protocol.ts'
import { isBlank } from '../tree.ts'
import { NO_PAGE, refuse } from './refused.ts'

interface Text { readonly name: string; readonly text: string }

/** Of a page that is not there it is told which ones are. */
function onThePage(sheet: string, name: string): Element {
  const all = elements(sheet), pages = [...new Set(all.flatMap(({ mark }) => pageIn(mark) ?? []))], page = isPageName(name) ? name : pageIn(name)
  return all.find(({ mark }) => mark === asMark(name))
    ?? refuse('no_place', page === undefined || pages.includes(page) ? `there is no element ${name} in the page` : `there is no page ${page}; ${thereAre(pages)}`)
}

/** `e12/e3` is the third element of the part that e12 asks for, `menu:e12` is on the page menu, and `menu` is all of that page. */
export function elementAt(sheet: string, parts: readonly Text[], mark: string): Answers['element'] {
  if (isBlank(sheet)) refuse('no_place', NO_PAGE)
  const [first = '', ...inner] = mark.split('/')
  let within: Text | undefined, found = onThePage(sheet, first)
  for (const name of inner) {
    const { tag } = found
    within = parts.find(p => p.name === tag) ?? refuse('no_place', `there is no ${mark}: ${tag} is not a part`)
    found = elements(within.text, tag).find(e => e.mark === `${tag}/${name}`) ?? refuse('no_place', `there is no element ${name} in the part ${tag}`)
  }
  return { text: (within?.text ?? sheet).slice(found.from, found.to), ...(within ? { in: within.name } : {}) }
}
