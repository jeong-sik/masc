// What lies at a place of a drawing: the smallest thing there that somebody wrote.
import type { Placed } from '../eyes/nodes.ts'
import type { Answers } from '../protocol.ts'
import type { Remembered } from '../remember.ts'

const MOST_SAID = 40
/** Its words up to a whole letter. An emoji takes two places of a text, and half of one is nothing. */
const said = ({ tag, words, shows }: Placed) => {
  const letters = [...(words || shows || '')]
  return letters.length ? `${tag} "${letters.slice(0, MOST_SAID).join('')}${letters.length > MOST_SAID ? '…' : ''}"` : tag
}

export function placeAt({ nodes }: Remembered, x: number, y: number): Answers['place'] {
  const there = nodes.filter(n => x >= n.x && x <= n.x + n.w && y >= n.y && y <= n.y + n.h)
  // Of two that are as large as each other, the inner one comes later.
  const on = there.reduce<Placed | undefined>((least, n) => (least && least.w * least.h < n.w * n.h ? least : n), undefined)
  return on ? { mark: on.mark, say: said(on) } : { say: 'the empty ground' }
}
