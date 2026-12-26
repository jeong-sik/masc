// The markup of one element, as somebody wrote it.
import { type Element, elements } from '../nodes.ts'
import type { Answers } from '../protocol.ts'
import { refuse } from './refused.ts'

interface Text { readonly name: string; readonly text: string }

/** `e12/e3` is the third element of the part that e12 asks for. */
export function elementAt(sheet: string, parts: readonly Text[], mark: string): Answers['element'] {
  const [first = '', ...inner] = mark.split('/')
  const find = (text: string, name: string, where: string): Element => elements(text).find(e => e.mark === name) ?? refuse('no_place', `there is no element ${name} in ${where}`)
  let within: Text = { name: '', text: sheet }, found = find(sheet, first, 'the page')
  for (const name of inner) {
    const { tag } = found, part = parts.find(p => p.name === tag) ?? refuse('no_place', `there is no ${mark}: ${tag} is not a part`)
    within = part; found = find(part.text, name, `the part ${tag}`)
  }
  return { text: within.text.slice(found.from, found.to), ...(within.name ? { in: within.name } : {}) }
}
