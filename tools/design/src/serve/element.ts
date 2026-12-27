// The markup of one element, as somebody wrote it.
import { few } from '../few.ts'
import { type Element, elements } from '../nodes.ts'
import { rowsOf } from '../parts/rows.ts'
import { readMark } from '../parts/sheet.ts'
import type { Answers } from '../protocol.ts'
import { isBlank, pageOf } from '../tree.ts'
import { NO_PAGE, refuse } from './refused.ts'

interface Text { readonly name: string; readonly text: string }

/** `e12/e3` is the third element of the part that e12 asks for, and `act-button:2:hover/e3` that of the use that stands for its second kind. */
export function elementAt(sheet: string, parts: readonly Text[], mark: string): Answers['element'] {
  const shown = readMark(mark)
  if (shown) {
    const { given, part, kind, inner } = shown
    if (given !== undefined) return elementAt(sheet, parts, given + inner)
    if (!parts.some(p => p.name === part)) refuse('no_place', `there is no part ${part}${parts.length ? `; there is ${few(parts.map(p => p.name))}` : ''}`)
    const row = rowsOf(pageOf(sheet), parts.map(({ name, text }) => ({ name, html: text }))).rows.find(r => r.part === part && r.kind === kind) ?? refuse('no_place', `the page has no use of ${part} that would be its kind ${kind}`)
    return row.at === undefined ? elementAt(`<${part}></${part}>`, parts, `e1${inner}`) : elementAt(sheet, parts, row.at + inner)
  }
  if (isBlank(sheet)) refuse('no_place', NO_PAGE)
  const [first = '', ...inner] = mark.split('/')
  const find = (text: string, name: string, part?: string): Element =>
    elements(text, part).find(e => e.mark === (part === undefined ? name : `${part}/${name}`)) ?? refuse('no_place', `there is no element ${name} in ${part === undefined ? 'the page' : `the part ${part}`}`)
  let within: Text | undefined, found = find(sheet, first)
  for (const name of inner) {
    const { tag } = found
    within = parts.find(p => p.name === tag) ?? refuse('no_place', `there is no ${mark}: ${tag} is not a part`)
    found = find(within.text, name, tag)
  }
  return { text: (within?.text ?? sheet).slice(found.from, found.to), ...(within ? { in: within.name } : {}) }
}
