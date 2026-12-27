// The markup of one element, as somebody wrote it.
import { type Element, elements } from '../nodes.ts'
import { asMark } from '../page-name.ts'
import type { Answers } from '../protocol.ts'
import { isBlank } from '../tree.ts'
import { NO_PAGE, refuse } from './refused.ts'

interface Text { readonly name: string; readonly text: string }

/** `e12/e3` is the third element of the part that e12 asks for, `menu:e12` is on the page menu, and `menu` is all of that page. */
export function elementAt(sheet: string, parts: readonly Text[], mark: string): Answers['element'] {
  if (isBlank(sheet)) refuse('no_place', NO_PAGE)
  const [first = '', ...inner] = mark.split('/')
  const find = (text: string, name: string, part?: string): Element =>
    elements(text, part).find(e => e.mark === (part === undefined ? asMark(name) : `${part}/${name}`)) ?? refuse('no_place', `there is no element ${name} in ${part === undefined ? 'the page' : `the part ${part}`}`)
  let within: Text | undefined, found = find(sheet, first)
  for (const name of inner) {
    const { tag } = found
    within = parts.find(p => p.name === tag) ?? refuse('no_place', `there is no ${mark}: ${tag} is not a part`)
    found = find(within.text, name, tag)
  }
  return { text: (within?.text ?? sheet).slice(found.from, found.to), ...(within ? { in: within.name } : {}) }
}
