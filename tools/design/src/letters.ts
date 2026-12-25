// The letters that a sheet can show, read from its source: also those that
// wait behind a pointer or a menu, and those that styles write.
import { type DefaultTreeAdapterTypes, parseFragment } from 'parse5'

// What a browser adds by itself: the end of a line cut short, the points of a
// list, a hyphen, quotation marks.
const BY_ITSELF = '\u00a0…•◦▪‐“”‘’'
const FIRST_PRINTED = 0x20, LAST_PRINTED = 0x7e, LAST_CODE = 0x10ffff
const ESCAPED = /\\([0-9a-f]{1,6})/gi

export function lettersOf(sources: readonly string[]): Set<string> {
  const found = new Set<string>(BY_ITSELF)
  for (let code = FIRST_PRINTED; code <= LAST_PRINTED; code++) found.add(String.fromCodePoint(code))
  const add = (text: string) => { for (const letter of text) if (letter >= ' ') found.add(letter) }
  // The parser turns &middot; and &#8212; into their letters.
  const walk = (node: DefaultTreeAdapterTypes.Node) => {
    if ('value' in node) add(node.value)
    if ('attrs' in node) for (const { value } of node.attrs) add(value)
    if ('content' in node) walk(node.content)
    if ('childNodes' in node) node.childNodes.forEach(walk)
  }
  for (const source of sources) {
    walk(parseFragment(source))
    for (const [, digits] of source.matchAll(ESCAPED)) { const code = parseInt(digits!, 16); if (code >= FIRST_PRINTED && code <= LAST_CODE) add(String.fromCodePoint(code)) }
  }
  // Styles can set any of them in capitals.
  for (const letter of [...found]) { add(letter.toUpperCase()); add(letter.toLowerCase()) }
  return found
}
