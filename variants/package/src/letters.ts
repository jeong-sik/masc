// The letters that a sheet can show, read from its source: also those that
// wait behind a pointer or a menu, and those that styles write.
import type { DefaultTreeAdapterTypes as Tree } from 'parse5'
import { nodesOf, pageOf, partOf } from './tree.ts'

/** What a draft is written in. */
export type Sources = readonly [page: string, ...parts: string[]]
/** Each as it is drawn. A page has tags of its own that say something, such as body, and a part can begin with a row of a table. */
export const treesOf = ([page, ...parts]: Sources): (Tree.Document | Tree.DocumentFragment)[] => [pageOf(page), ...parts.map(part => partOf(part))]

// What a browser adds by itself: the end of a line cut short, the points of a
// list, a hyphen, quotation marks.
const BY_ITSELF = '\u00a0…•◦▪‐“”‘’'
const FIRST_PRINTED = 0x20, LAST_PRINTED = 0x7e, LAST_CODE = 0x10ffff
const ESCAPED = /\\([0-9a-f]{1,6})/gi

/** A number can be the only text in a draft. A counter falls back to decimal
 *  outside its range. This function also runs inside the page. */
export function counterLetters(style: string, numbered: boolean): string {
  const digits = '0123456789'
  for (const [name] of style.matchAll(/[-\w\u0080-\uffff]+/g)) {
    switch (name.toLowerCase()) {
      case 'hangul':
      case 'hangul-consonant':
      case 'korean-hangul-formal':
      case 'korean-hanja-informal':
      case 'korean-hanja-formal':
        return digits + '가나다라마바사아자차카타파하ㄱㄴㄷㄹㅁㅂㅅㅇㅈㅊㅋㅌㅍㅎ영일이삼사오육칠팔구십백천너스零一二三四五六七八九十百千壹貳參拾仟'
    }
  }
  return numbered ? digits : ''
}

export function lettersOf(sources: Sources): Set<string> {
  const found = new Set<string>(BY_ITSELF)
  for (let code = FIRST_PRINTED; code <= LAST_PRINTED; code++) found.add(String.fromCodePoint(code))
  // One that is written in pieces, as in the name of a file on a Mac, is drawn whole where the font has it whole.
  const add = (text: string) => { for (const letter of text + text.normalize('NFC')) if (letter >= ' ') found.add(letter) }
  for (const source of sources) {
    add(counterLetters(source, false))
    for (const [, digits] of source.matchAll(ESCAPED)) { const code = parseInt(digits!, 16); if (code >= FIRST_PRINTED && code <= LAST_CODE) add(String.fromCodePoint(code)) }
  }
  // The parser turns &middot; and &#8212; into their letters.
  for (const tree of treesOf(sources)) for (const node of nodesOf(tree)) {
    if ('value' in node) add(node.value)
    if ('attrs' in node) for (const { value } of node.attrs) add(value)
  }
  // Styles can set any of them in capitals.
  for (const letter of [...found]) { add(letter.toUpperCase()); add(letter.toLowerCase()) }
  return found
}
