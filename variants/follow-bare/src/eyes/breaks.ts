// Where a line ends inside a word, and how much room the whole of it would
// need. Runs inside the page.
import type { Inside } from './inside.ts'

/** A word that stands on more than one line. */
export interface Broken {
  readonly word: string
  /** All of it, in px. */
  readonly wide: number
  /** What a line has there. Null where that is enough, and a browser may break the word all the same. */
  readonly has: number | null
  /** A closing mark and the letter behind it, between which even `keep-all` lets a line end: it holds letters and digits together, and nothing else. */
  readonly joint: string | null
}

export function breaks({ style }: Inside) {
  const HANGUL = /[\u1100-\u11ff\u3130-\u318f\uac00-\ud7a3]/, LONGEST = 48
  // These are written without spaces, so their lines end between any two letters, or where only a dictionary finds a word.
  const FREE = '\\p{scx=Han}\\p{scx=Hira}\\p{scx=Kana}\\p{scx=Thai}\\p{scx=Laoo}\\p{scx=Khmr}\\p{scx=Mymr}'
  const DASH = '\\-\\u2013\\u2014/', WHOLE = `[^\\s\\u200b\\u00ad${DASH}${FREE}]+`, LETTER = `(?![${FREE}])[\\p{L}\\p{M}\\p{N}]`
  // Between two letters, and in a number such as 17:50 or 1,200.
  const INSIDE = new RegExp(`(?<=${LETTER})(?=${LETTER})|(?<=\\d[:.,])(?=\\d)|(?<=\\d)(?=[:.,]\\d)`, 'uy')
  // Behind a quotation, a bracket or a percentage stands a particle, which has no line of its own.
  const JOINT = /^[\p{Pe}\p{Pf}%\u2103][\uac00-\ud7a3]$/u
  const START = new RegExp(`${WHOLE}$`, 'u'), REST = new RegExp(`^${WHOLE}[${DASH}]?`, 'u')
  const range = document.createRange()
  const pieces = (node: Text, from: number, to: number) => { range.setStart(node, from); range.setEnd(node, to); return [...range.getClientRects()].map(r => r.width) }

  /** The word that goes on behind the end of a line, if one does. `host` is the box that holds the line. */
  return (node: Text, end: number, host: Element): Broken | null => {
    const text = node.data, two = text.slice(end - 1, end + 1), { wordBreak, lineBreak, hyphens } = style(node.parentElement!)
    const joint = wordBreak === 'keep-all' && JOINT.test(two) ? two : null
    INSIDE.lastIndex = end
    if (!joint && !INSIDE.test(text)) return null
    // Where a browser parts words by their syllables it draws a hyphen, which no script sees. It parts no Hangul and no numbers.
    if (hyphens === 'auto' && !HANGUL.test(two) && !/\d/.test(two)) return null
    // In letters that are turned each one looks like a line of its own.
    if (pieces(node, end - 1, end + 1).length < 2) return null
    // Some closing marks belong to no word, such as 』. The word stands before it.
    const last = joint ? end - 1 : end, from = last - (START.exec(text.slice(0, last))?.[0].length ?? 0), to = end + (REST.exec(text.slice(end))?.[0].length ?? 0)
    const parts = pieces(node, from, to), wide = parts.reduce((a, b) => a + b, 0)
    const { paddingLeft, paddingRight } = style(host), inner = host.clientWidth - parseFloat(paddingLeft) - parseFloat(paddingRight)
    const room = host instanceof HTMLElement && host.offsetWidth ? (host.getBoundingClientRect().width / host.offsetWidth) * inner : Infinity
    const isFree = wordBreak === 'break-all' || lineBreak === 'anywhere' || (wordBreak !== 'keep-all' && HANGUL.test(two))
    // Beside something that floats, or as one of several things in a row, a line has less than its box.
    const has = wide > room ? Math.floor(room) : isFree || joint ? null : Math.floor(Math.max(...parts))
    return { word: text.slice(from, to).slice(0, LONGEST), wide: Math.ceil(wide), has, joint }
  }
}
